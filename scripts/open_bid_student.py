"""Fit and select a compact L2 open-bid model using the standard Python library."""
from collections import Counter
from dataclasses import dataclass
import hashlib
import json
import math
import shutil
from pathlib import Path

from open_bid_features import FEATURE_NAMES, VERSION, action_rows, best, predict, public_view
from run_open_bid_study import write


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


@dataclass
class Example:
    view: dict
    stock: int
    teacher: int
    target: dict
    rows: dict
    groups: list
    seed: int


def example(sample, seat, seed):
    view = public_view(sample, seat)
    est = sample["estimate"]
    stock, teacher = est["baseline"], est["chosen"]
    arms = est["alternatives"]
    target = {a["bid"]: a["deltaToBaseline"] for a in arms}
    if (len(target) != len(arms) or stock not in target or abs(target[stock]) >= 1e-9
            or not all(map(math.isfinite, target.values())) or best(target, stock) != teacher):
        raise ValueError("Invalid teacher alternatives or tie break")
    rows = action_rows(view, stock, target)
    n = len(view["hand"])
    jokers = view["hand"].count("🃏 Джокер")
    spread = max(view["scores"]) - min(view["scores"])
    groups = ["all", f'block{view["block"]}', "short" if n <= 3 else "medium" if n <= 6 else "long"]
    flags = {"joker": jokers > 0, "twoJokers": jokers == 2, "noTrump": view["trump"] is None,
             "dealerRestricted": len(target) < n + 1, "premiumEligible": view["premiumEligible"],
             "largeScoreGap": spread >= 500, "zeroAllowed": 0 in target, "maximumAllowed": n in target,
             "teacherZero": teacher == 0, "teacherMaximum": teacher == n,
             "longNoTrump": n >= 7 and view["trump"] is None, "zeroForbidden": 0 not in target,
             "latePremium": view["premiumEligible"] and view["round"] == {1: 7, 2: 3, 3: 7, 4: 3}[view["block"]]}
    groups.extend(key for key, present in flags.items() if present)
    return Example(view, stock, teacher, target, rows, groups, seed)


def examples(jobs, load_game):
    for job in jobs:
        game = load_game(job)
        for sample in game["samples"]:
            yield example(sample, game["seat"], game["seed"])


class Ridge:
    """Weighted sufficient statistics. Each position contributes total weight one."""
    def __init__(self, width):
        self.gram = [[0.0] * (i + 1) for i in range(width)]
        self.xy = [0.0] * width
        self.positions = 0

    def add(self, obs):
        self.positions += 1
        weight = 1 / len(obs.rows)
        for bid, row in obs.rows.items():
            y = obs.target[bid]
            nonzero = [(i, x) for i, x in enumerate(row) if x]
            for k, (i, x) in enumerate(nonzero):
                wx = weight * x
                self.xy[i] += wx * y
                lower = self.gram[i]
                for j, other in nonzero[:k + 1]:
                    lower[j] += wx * other

    def solve(self, penalty):
        if self.positions == 0 or not penalty > 0:
            raise ValueError("Ridge requires data and a positive penalty")
        n = self.positions
        # The stock action has an exactly zero vector. Scaling without centering preserves it.
        scales = [math.sqrt(row[i] / n) if row[i] else 1.0 for i, row in enumerate(self.gram)]
        lower = []
        rhs = []
        for i, values in enumerate(self.gram):
            row = [v / (n * scales[i] * scales[j]) for j, v in enumerate(values)]
            row[i] += penalty
            for j in range(i):
                row[j] = (row[j] - sum(row[k] * lower[j][k] for k in range(j))) / lower[j][j]
            row[i] = math.sqrt(row[i] - sum(v * v for v in row[:i]))
            lower.append(row)
            rhs.append((self.xy[i] / (n * scales[i]) - sum(row[j] * rhs[j] for j in range(i))) / row[i])
        beta = [0.0] * len(rhs)
        for i in reversed(range(len(rhs))):
            beta[i] = (rhs[i] - sum(lower[j][i] * beta[j] for j in range(i + 1, len(rhs)))) / lower[i][i]
        return scales, beta


def raw_weights(model):
    beta, scales = model["coefficients"], model["scales"]
    if (len(beta) != len(FEATURE_NAMES) or len(scales) != len(beta)
            or not all(math.isfinite(b) for b in beta) or not all(math.isfinite(s) and s > 0 for s in scales)):
        raise ValueError("Invalid normalized ridge coefficients")
    return [b / scale for b, scale in zip(beta, scales)]


def assess(data, weights, include_groups=False):
    totals = {}
    for obs in data:
        chosen, _ = predict(obs.rows, obs.stock, weights)
        optimum = max(obs.target.values())
        for group in obs.groups if include_groups else ("all",):
            t = totals.setdefault(group, Counter())
            t["positions"] += 1
            t["stockRegret"] += optimum - obs.target[obs.stock]
            t["studentRegret"] += optimum - obs.target[chosen]
            t["teacherRegret"] += optimum - obs.target[obs.teacher]
            t["studentVsStock"] += chosen != obs.stock
            t["studentVsTeacher"] += chosen != obs.teacher
            t["stockVsTeacher"] += obs.stock != obs.teacher
    return {tag: {k: (v if k == "positions" else v / t["positions"]) for k, v in t.items()} for tag, t in totals.items()}


def rare_suites(challenge, weights):
    # First qualifying position per independent game, in protocol order, up to 16 per group.
    suites = {}
    cases = []
    for group in ("twoJokers", "longNoTrump", "latePremium", "zeroForbidden", "largeScoreGap"):
        seen = set()
        selected = []
        for obs in challenge:
            if len(selected) == 16:
                break
            if group in obs.groups and obs.seed not in seen:
                seen.add(obs.seed)
                selected.append(obs)
                chosen, _ = predict(obs.rows, obs.stock, weights)
                cases.append(dict(group=group, seed=obs.seed, observation=obs.view, stock=obs.stock,
                                  teacher=obs.teacher, student=chosen, regret=max(obs.target.values()) - obs.target[chosen]))
        suites[group] = assess(selected, weights).get("all", {"positions": 0})
    return suites, cases


def freeze(path, data):
    if path.exists():
        if json.loads(path.read_text()) != data:
            raise ValueError(f"Frozen artifact differs: {path}. Use a new run directory.")
    else:
        write(path, data)


def train(directory, manifest, load_game):
    jobs = manifest["jobs"]
    seeds = [s for job in jobs for s in (job["seed"], job["teacherSeed"])]
    if len(seeds) != len(set(seeds)) or manifest["version"] != 1:
        raise ValueError("Unsupported protocol or overlapping games")
    partitions = {part: [job for job in manifest["jobs"] if job["split"] == part]
                  for part in ("training", "selection", "challenge")}
    ridge = Ridge(len(FEATURE_NAMES))
    coverage = Counter()
    for item in examples(partitions["training"], load_game):
        ridge.add(item)
        coverage.update(item.groups)

    selection = list(examples(partitions["selection"], load_game))
    if not selection:
        raise ValueError("An independent selection panel is required")
    candidates = []
    for penalty in manifest["penalties"]:
        scales, beta = ridge.solve(penalty)
        model = dict(penalty=penalty, scales=scales, coefficients=beta)
        performance = assess(selection, raw_weights(model))["all"]
        candidates.append((model, performance))
    model, _ = min(candidates, key=lambda pair: (pair[1]["studentRegret"], -pair[0]["penalty"]))
    model.update(schemaVersion=1, featureVersion=VERSION, features=FEATURE_NAMES, family="L2 linear regression",
                 normalization="(phi(s,b)-phi(s,stock))/trainingWeightedRMS; no intercept",
                 target="teacher mean block margin relative to stock bid", scope="hard four-seat individual open bid",
                 tieTolerance=1e-9, teacherSHA256=manifest["teacherSHA256"],
                 trainingProtocolSHA256=digest(directory / "protocol.json"),
                 featureSourceSHA256=digest(Path(__file__).with_name("open_bid_features.py")),
                 trainingSourceSHA256=digest(Path(__file__)))
    path = directory / "model.json"
    freeze(path, model)
    model_hash = digest(path)
    (directory / "model.sha256").write_text(model_hash + "  model.json\n")
    # Read challenge labels only after the selected coefficients have been serialized.
    challenge = list(examples(partitions["challenge"], load_game))
    weights = raw_weights(json.loads(path.read_text()))
    rare_metrics, rare_cases = rare_suites(challenge, weights)
    write(directory / "rare-cases.json", rare_cases)
    shutil.copyfile(Path(__file__).with_name("open_bid_features.py"), directory / "feature-spec.py")
    selection_metrics = assess(selection, weights, include_groups=True)
    challenge_metrics = assess(challenge, weights, include_groups=True)
    fixtures = []
    used = set()
    for item in challenge:
        if used.issuperset(item.groups):
            continue
        choice, scores = predict(item.rows, item.stock, weights)
        fixtures.append(dict(observation=item.view, stock=item.stock, legal=list(item.rows),
                             predictedDelta=scores, choice=choice))
        used.update(item.groups)
    write(directory / "parity-fixtures.json", fixtures)
    report = dict(modelSHA256=model_hash, games={k: len(v) for k, v in partitions.items()},
                  trainingCoverage=dict(coverage), selectionCandidates=[dict(penalty=m["penalty"], **s) for m, s in candidates],
                  selection=selection_metrics, challenge=challenge_metrics, rareCases=rare_metrics)
    write(directory / "metrics.json", report)
    write_report(directory, model, report, rare_cases)
    print(f'Frozen model {model_hash}; lambda={model["penalty"]}; selection: {selection_metrics["all"]}', flush=True)


def write_report(directory, model, metrics, cases):
    def dec(value):
        return f"{value:.2f}".replace(".", ",")

    def table_row(label, data):
        if not data["positions"]:
            return f"| {label} | 0 | — | — | — | — | — |"
        return (f'| {label} | {data["positions"]} | {dec(data["stockRegret"])} | {dec(data["studentRegret"])} | '
                f'{dec(data["teacherRegret"])} | {dec(100 * data["studentVsTeacher"])}% | {dec(100 * data["studentVsStock"])}% |')

    panels = metrics["games"]
    lines = ["# JCR-017. Обучение модели открытого заказа", "",
             f'Обучение использовало {panels["training"]} независимых полных партий, выбор регуляризации — '
             f'{panels["selection"]}. Для проверки сложных случаев выделены ещё {panels["challenge"]} партий. '
             'В каждом матче размечены открытые заказы одного места. Места, столы (hard и смешанный) и стратегии '
             'сбора (учитель и штатный hard) сбалансированы. Учитель доигрывал по 32 расклада на каждый разрешённый заказ.', "",
             "## Упущенные очки", "",
             "Для каждого решения считаем разницу между лучшей оценкой учителя и оценкой выбранного заказа. "
             "Единица измерения — очки отрыва от среднего счёта соперников к концу блока, усреднённые по позициям. "
             "Ноль соответствует выбору лучшей альтернативы. Доля побед в матче проверяется на этапе 5.", "",
             "| Панель | Позиций | Hard | Модель | Учитель | Модель расходится с учителем | Модель меняет заказ hard |",
             "|---|---:|---:|---:|---:|---:|---:|",
             table_row("Выбор модели", metrics["selection"]["all"]),
             table_row(f'Все позиции проверочных партий ({panels["challenge"]})', metrics["challenge"]["all"]), "",
             "## Покрытие выборки", "",
             "Частота среди всех размеченных позиций приведена до отбора редких случаев. Строки могут пересекаться.", "",
             "| Ситуация | Обучение | Выбор модели |", "|---|---:|---:|"]
    names = {"block1": "Блок 1", "block2": "Блок 2", "block3": "Блок 3", "block4": "Блок 4",
             "short": "1–3 карты", "medium": "4–6 карт", "long": "7–9 карт", "joker": "Есть джокер",
             "twoJokers": "Два джокера", "noTrump": "Без козыря", "dealerRestricted": "Запрет дилера",
             "premiumEligible": "Возможна премия", "largeScoreGap": "Разрыв между лидером и последним ≥ 500",
             "zeroAllowed": "Разрешён ноль", "maximumAllowed": "Разрешён максимум", "teacherZero": "Учитель выбрал ноль",
             "teacherMaximum": "Учитель выбрал максимум", "longNoTrump": "7–9 карт без козыря",
             "latePremium": "Премия возможна перед последней раздачей блока", "zeroForbidden": "Дилеру запрещён ноль"}
    for group, name in names.items():
        train_count = metrics["trainingCoverage"].get(group, 0)
        val_count = metrics["selection"].get(group, {}).get("positions", 0)
        lines.append(f'| {name} | {train_count} ({dec(100 * train_count / metrics["trainingCoverage"]["all"])}%) | '
                     f'{val_count} ({dec(100 * val_count / metrics["selection"]["all"]["positions"])}%) |')
    lines += ["", "## Отдельная подборка редких случаев", "",
              "Для каждой группы взята первая подходящая позиция в каждой из первых 16 подходящих проверочных партий. "
              "Группы и порядок зафиксированы в коде до выбора коэффициентов. [Раздачи и решения](rare-cases.json).", "",
              "| Группа | Позиций | Hard | Модель | Учитель | Модель расходится с учителем | Модель меняет заказ hard |",
              "|---|---:|---:|---:|---:|"]
    lines.extend(table_row(names[group], summary) for group, summary in metrics["rareCases"].items())
    if cases:
        worst = max(cases, key=lambda case: case["regret"])
        hand = ", ".join(worst["observation"]["hand"])
        lines += ["", f'Наибольшая потеря в этой подборке — {dec(worst["regret"])} очка. Рука {hand}, '
                  f'козырь {worst["observation"]["trump"] or "отсутствует"}. Hard заказал {worst["stock"]}, '
                  f'модель выбрала {worst["student"]}, учитель — {worst["teacher"]}.']
    lines += ["", "## Замороженный кандидат", "",
              f'Линейная регрессия с L2-регуляризацией, {len(FEATURE_NAMES)} коэффициентов. '
              f'Минимальные средние потери на панели выбора получены при λ = {model["penalty"]}. '
              'Внутри позиции все разрешённые заказы имеют одинаковый вес, все позиции имеют одинаковый суммарный вес. '
              'Модель предсказывает разницу относительно штатного заказа. Из признаков заказа вычитаются признаки '
              'штатного, результат делится на среднеквадратический масштаб, рассчитанный по обучающим данным. '
              'Свободный член равен нулю. При равенстве оценок с точностью 1e-9 выбирается штатный заказ, если он среди лучших, иначе меньший.', "",
              "Состав руки кодируется рангами, козырями, старшими последовательностями и длинами мастей. "
              "Ранговая функция даёт по каждой карте фиксированный вес. Свёртка этих весов даёт признаки "
              "точного заказа и недобора. Они взаимодействуют с заказом, счётом, открытыми объявлениями и шансом на премию. "
              "[Точные формулы и порядок признаков](feature-spec.py).", "",
              f'Контрольная сумма SHA-256 модели — `{metrics["modelSHA256"]}`. '
              '[Модель с масштабами и коэффициентами](model.json) · [Ошибки по значениям λ, панелям и группам](metrics.json) · '
              '[Эталонные позиции для переноса на Swift](parity-fixtures.json) · [Протокол разметки](protocol.json).', ""]
    (directory / "REPORT.md").write_text("\n".join(lines))
