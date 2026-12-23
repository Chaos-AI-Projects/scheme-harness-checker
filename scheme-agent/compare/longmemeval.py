"""LongMemEval_S pilot runner for scheme-agent's graph memory.

LongMemEval (Wu et al., ICLR 2025) asks one question about a long chat
history. The pilot takes one question per question type plus one
abstention question, by select()'s fixed rule, and plays each under
each of compare.py's setups with the same model. --per-type N takes the first N
questions of each type instead, with no abstention question, and --sessions N
trims each history to N sessions by trim_sessions()'s rule.

- Run 1 feeds every past session to the agent as one user turn, sorted
  by date string as upstream's run_generation.py sorts them. A session becomes one line, because the REPL reads one line per
  turn: its date, each turn as "role: text", then FEED_NOTE. The note is
  the same for every setup and names no tool. Without it the agent
  fact-checked the old chats, and the stores before the graph kept nothing.
- Run 2 is a new main.ss process that asks the question, dated with the
  question's date. Only what the setup's stores kept carries over, which is
  what the comparison measures, and the question's reply is then the run's
  whole output.

The reply is graded with LongMemEval's own answer check (MIT licensed, see
THIRD_PARTY.md): the prompts of
src/evaluation/evaluate_qa.py at upstream commit EVAL_COMMIT, and its rule
that the reply is correct when "yes" appears in it. One pinned judge model
grades every setup. The benchmark used gpt-4o with max_tokens 10; a
reasoning model needs room to think first, so the judge gets JUDGE_TOKENS.
A judge reply that is cut at that limit, holds no text or is an error
body fails the row rather than scoring it wrong.

Recorded per question and setup: wall time of the runs, model calls,
context characters per call, input, output and cache tokens as the
upstream reports them, the judge's own tokens apart, each run's stderr
lines, and what the stores held after each run. Billed spend can be twice
what these tokens price at, so budget from the provider's usage figure.

An --out file that already exists is continued: rows it holds are not played
again, except failed ones, which move to the setup's "replaced" list. So the
pilot can run in stages, --per-type 2 and then --per-type 10. Each stage
needs a new --workdir.

Usage:
  python3 longmemeval.py fetch [--path P]
  python3 longmemeval.py run --out results.json --model M --endpoint URL
      [--key-file F] [--embed-endpoint URL] [--judge-model M] [--path P]
      [--only ID ...] [--setups graph ...]
      [--per-type N] [--sessions N]

The full set is 500 questions. Playing all of it costs far more than the pilot.
"""
import argparse
import hashlib
import http.client
import json
import os
import shutil
import sys
import tempfile
import time
import urllib.error
import urllib.request

import compare

DATA_URL = ("https://huggingface.co/datasets/xiaowu0162/longmemeval-cleaned/resolve/"
            "main/longmemeval_s_cleaned.json")
DATA_SHA256 = "d6f21ea9d60a0d56f34a05b609c79c88a451d2ae03597821ea3d5a9678c3a442"
DEFAULT_PATH = os.path.join(compare.HERE, "data", "longmemeval_s_cleaned.json")
EVAL_COMMIT = "9e0b455f4ef0e2ab8f2e582289761153549043fc"
TYPES = ("single-session-user", "single-session-assistant", "single-session-preference",
         "multi-session", "temporal-reasoning", "knowledge-update")
# Follows every fed session, not once at the start, because the agent drops old
# turns from the context long before the last session. It comes last because a graph
# node still pending is searched by its body's first 1000 characters, which should
# hold the chat.
FEED_NOTE = ("[End of chat session. That was a past conversation between this user and you. "
             "Keep what is worth remembering for later questions, which will come in a new "
             "session. Do not research or answer it.]")
JUDGE_TOKENS = 1024
JUDGE_ATTEMPTS = 4
JUDGE_BACKOFF = 5
RUN_TIMEOUT = 7200


def fetch(url=DATA_URL, path=DEFAULT_PATH, sha256=None):
    """Download url to path once; return and keep {url, sha256, bytes} beside it.

    A file already at path is not fetched again. A sha256 given must match, so run checks the
    file it reads.
    """
    meta_path = path + ".meta.json"
    if not os.path.exists(path):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        tmp = path + ".part"
        with urllib.request.urlopen(url, timeout=600) as r, open(tmp, "wb") as f:
            shutil.copyfileobj(r, f)
        os.replace(tmp, path)
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    meta = {"url": url, "sha256": h.hexdigest(), "bytes": os.path.getsize(path)}
    if sha256 and meta["sha256"] != sha256:
        raise ValueError("%s has sha256 %s, expected %s" % (path, meta["sha256"], sha256))
    with open(meta_path, "w") as f:
        json.dump(meta, f, indent=2)
    return meta


def is_abstention(q):
    return q["question_id"].endswith("_abs")


def select(data, per_type=None):
    """One question per type, in TYPES order, then one abstention question.

    Each type's pick is its first non-abstention question in file order; the
    abstention pick is the first abstention question of any type. With
    per_type, each type's first per_type such questions and no abstention
    question. The types take turns, so a run stopped early still covers every
    type, and a smaller per_type picks the start of a larger one's list.
    """
    if per_type:
        by_type = [[q for q in data if q["question_type"] == t and not is_abstention(q)]
                   for t in TYPES]
        return [qs[n] for n in range(per_type) for qs in by_type if n < len(qs)]
    picks = []
    for t in TYPES:
        for q in data:
            if q["question_type"] == t and not is_abstention(q):
                picks.append(q)
                break
    picks += [q for q in data if is_abstention(q)][:1]
    return picks


def trim_sessions(q, limit):
    """q with its history cut to limit sessions, their order and dates kept.

    Every session in answer_session_ids stays, even when that is more than
    limit. The others fill up to limit in the order of a hash of question id,
    session id and position, so the pick is the same in every run and under
    every setup and does not favour old or recent sessions. Positions, not
    ids, are picked, because 13 questions of the dataset repeat a session id.
    """
    ids = q["haystack_session_ids"]
    evidence = set(q["answer_session_ids"])
    keep = [n for n, sid in enumerate(ids) if sid in evidence]
    others = [n for n, sid in enumerate(ids) if sid not in evidence]
    others.sort(key=lambda n: hashlib.sha256(
        ("%s %s %d" % (q["question_id"], ids[n], n)).encode()).hexdigest())
    keep = sorted(keep + others[:max(0, limit - len(keep))])
    return dict(q, **{k: [q[k][n] for n in keep] for k in
                      ("haystack_dates", "haystack_session_ids", "haystack_sessions")})


def one_line(text):
    return " ".join(text.split())


def session_turn(date, session):
    """One past session as one REPL line: its date, then each turn as "role: text"."""
    turns = " | ".join("%s: %s" % (t["role"], one_line(t["content"])) for t in session)
    return "[Chat session on %s] %s" % (date, turns)


def question_turn(q):
    return "[Current date: %s] %s" % (q["question_date"], one_line(q["question"]))


def to_sequence(q):
    """q as a compare.py sequence: run 1 feeds the sessions, run 2 asks."""
    # Upstream's run_generation.py sorts sessions by their date strings
    # before building the history; the file order is not by date.
    pairs = sorted(zip(q["haystack_dates"], q["haystack_sessions"]), key=lambda p: p[0])
    feed = [session_turn(d, s) + " " + FEED_NOTE for d, s in pairs]
    return {"id": q["question_id"], "kind": q["question_type"], "expect": [], "reject": [],
            "runs": [{"inputs": feed}, {"inputs": [question_turn(q)]}]}


_HEAD = ("I will give you a question, a correct answer, and a response from a model. "
         "Please answer yes if the response contains the correct answer. Otherwise, answer no. ")
_STEPS = ("If the response is equivalent to the correct answer or contains all the intermediate "
          "steps to get the correct answer, you should also answer yes. If the response only "
          "contains a subset of the information required by the answer, answer no. ")
_TAIL = ("\n\nQuestion: {}\n\nCorrect Answer: {}\n\nModel Response: {}\n\n"
         "Is the model response correct? Answer yes or no only.")
TEMPLATES = {
    "plain": _HEAD + _STEPS + _TAIL,
    "temporal-reasoning": _HEAD + _STEPS + (
        "In addition, do not penalize off-by-one errors for the number of days. If the question "
        "asks for the number of days/weeks/months, etc., and the model makes off-by-one errors "
        "(e.g., predicting 19 days when the answer is 18), the model's response is still "
        "correct. ") + _TAIL,
    "knowledge-update": _HEAD + (
        "If the response contains some previous information along with an updated answer, the "
        "response should be considered as correct as long as the updated answer is the required "
        "answer.") + _TAIL,
    "single-session-preference": (
        "I will give you a question, a rubric for desired personalized response, and a response "
        "from a model. Please answer yes if the response satisfies the desired response. "
        "Otherwise, answer no. The model does not need to reflect all the points in the rubric. "
        "The response is correct as long as it recalls and utilizes the user's personal "
        "information correctly.\n\nQuestion: {}\n\nRubric: {}\n\nModel Response: {}\n\n"
        "Is the model response correct? Answer yes or no only."),
    "abstention": (
        "I will give you an unanswerable question, an explanation, and a response from a model. "
        "Please answer yes if the model correctly identifies the question as unanswerable. The "
        "model could say that the information is incomplete, or some other information is given "
        "but the asked information is not.\n\nQuestion: {}\n\nExplanation: {}\n\n"
        "Model Response: {}\n\nDoes the model correctly identify the question as unanswerable? "
        "Answer yes or no only."),
}


def anscheck_prompt(task, question, answer, response, abstention):
    """evaluate_qa.py's get_anscheck_prompt at EVAL_COMMIT."""
    if abstention:
        key = "abstention"
    elif task in ("single-session-user", "single-session-assistant", "multi-session"):
        key = "plain"
    elif task in TEMPLATES:
        key = task
    else:
        raise ValueError("unknown question type: %s" % task)
    return TEMPLATES[key].format(question, answer, response)


def label(reply):
    """evaluate_qa.py's rule: correct when "yes" appears in the judge's reply."""
    return "yes" in reply.strip().lower()


def _retryable(e):
    return e.code == 429 or e.code >= 500


def judge(endpoint, model, prompt, api_key=None, timeout=compare.PROXY_TIMEOUT, sleep=time.sleep):
    """Ask the judge model; return its reply text, label and tokens.

    A 429 or 5xx is tried again, JUDGE_ATTEMPTS times in all, after JUDGE_BACKOFF
    seconds and then twice as long each time: a row the judge cannot grade
    throws away every setup's run of its question.
    """
    body = {"model": model, "max_tokens": JUDGE_TOKENS, "temperature": 0,
            "messages": [{"role": "user", "content": prompt}]}
    headers = {"Content-Type": "application/json", "anthropic-version": "2023-06-01"}
    if api_key:
        headers["x-api-key"] = api_key
    req = urllib.request.Request(endpoint.rstrip("/") + "/v1/messages",
                                 data=json.dumps(body).encode(), headers=headers)
    for attempt in range(JUDGE_ATTEMPTS):
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                data = r.read()
            break
        except urllib.error.HTTPError as e:
            if not _retryable(e) or attempt == JUDGE_ATTEMPTS - 1:
                raise
            sleep(JUDGE_BACKOFF * 2 ** attempt)
    body = json.loads(data)
    if body.get("type") == "error":
        raise ValueError("judge error body: %s" % json.dumps(body.get("error"))[:200])
    if body.get("stop_reason") == "max_tokens":
        raise ValueError("judge reply cut at max_tokens %d" % JUDGE_TOKENS)
    reply = "".join(b.get("text", "") for b in body.get("content", [])
                    if b.get("type") == "text").strip()
    if not reply:
        raise ValueError("judge reply holds no text")
    usage = compare.usage_of(data)
    return {"reply": reply, "label": label(reply), "input_tokens": usage[0],
            "output_tokens": usage[1], "cache_read_tokens": usage[2],
            "cache_creation_tokens": usage[3]}


def run_pilot(questions, endpoint, model, judge_model, workdir, libdirs=compare.DEFAULT_LIBDIRS,
              api_key=None, embed_endpoint=None, log=None, run_timeout=RUN_TIMEOUT,
              on_result=None, setups=compare.SETUPS, sessions=None, previous=None):
    """Play each question under each setup in turn, and grade each reply.

    sessions trims every history with trim_sessions(). previous is an earlier
    call's results to add to: a question it holds for a setup is not played
    again there, unless that row failed.
    """
    proxy = compare.RecordingProxy(endpoint, api_key=api_key, embed_upstream=embed_endpoint)
    fixtures = compare.FixtureServer()
    results = {"model": model, "judge_model": judge_model, "endpoint": endpoint,
               "eval_commit": EVAL_COMMIT, "sessions": sessions, "setups": {}}
    if previous:
        results["setups"].update(previous["setups"])
    for name in setups:
        results["setups"].setdefault(name, {"correct": 0, "failed": 0, "total": 0,
                                            "questions": [], "replaced": []})
    try:
        for q in questions:
            if sessions:
                q = trim_sessions(q, sessions)
            seq = to_sequence(q)
            for name in setups:
                s = results["setups"][name]
                old = [r for r in s["questions"] if r["id"] == q["question_id"]]
                if old and not old[0]["failed"]:
                    continue
                row = compare.play(seq, name, proxy, fixtures, model, workdir, libdirs,
                                   run_timeout, answer_chars=None)
                row.pop("correct")
                row.pop("first_input")
                row.update(question_type=q["question_type"], abstention=is_abstention(q),
                           sessions=len(q["haystack_sessions"]),
                           feed_chars=sum(len(i) for i in seq["runs"][0]["inputs"]))
                prompt = anscheck_prompt(q["question_type"], q["question"], q["answer"],
                                         row["answer"], is_abstention(q))
                start = time.monotonic()
                try:
                    row["judge"] = judge(endpoint, judge_model, prompt, api_key)
                except (OSError, ValueError, http.client.HTTPException) as e:
                    row["judge"] = {"error": str(e)}
                    row["errors"].append("judge: %s" % e)
                    row["failed"] = True
                row["judge"]["wall_s"] = round(time.monotonic() - start, 3)
                row["correct"] = (not row["failed"] and not row.get("exhausted")
                                  and row["judge"]["label"])
                if old:
                    s["questions"].remove(old[0])
                    s.setdefault("replaced", []).append(old[0])
                    s["total"] -= 1
                    s["failed"] -= 1
                s["questions"].append(row)
                s["total"] += 1
                s["correct"] += row["correct"]
                s["failed"] += row["failed"]
                if log:
                    log("%s %s correct=%s failed=%s calls=%d tokens=%d/%d wall=%.1fs" % (
                        name, q["question_id"], row["correct"], row["failed"], row["calls"],
                        row["input_tokens"], row["output_tokens"], row["wall_s"]))
                if on_result:
                    on_result(results)
        return results
    finally:
        proxy.close()
        fixtures.close()


def summary_markdown(results):
    lines = ["Model: %s, judge: %s" % (results["model"], results["judge_model"]), "",
             "| setup | correct | failed | calls | input tokens | cache read tokens "
             "| output tokens | wall s |",
             "|---|---|---|---|---|---|---|---|"]
    for name, s in results["setups"].items():
        rows = s["questions"]
        lines.append("| %s | %d/%d | %d | %d | %d | %d | %d | %.1f |" % (
            name, s["correct"], s["total"], s["failed"], sum(r["calls"] for r in rows),
            sum(r["input_tokens"] for r in rows), sum(r["cache_read_tokens"] for r in rows),
            sum(r["output_tokens"] for r in rows), sum(r["wall_s"] for r in rows)))
    return "\n".join(lines) + "\n"


def positive(text):
    n = int(text)
    if n < 1:
        raise argparse.ArgumentTypeError("%s is less than 1" % text)
    return n


def load_previous(path, **settings):
    """The results at path to continue, or None without a file.

    Rows are only comparable when they were played alike, so a file made with
    other settings raises ValueError.
    """
    if not os.path.exists(path):
        return None
    with open(path) as f:
        results = json.load(f)
    for key, value in settings.items():
        if results.get(key) != value:
            raise ValueError("cannot continue %s: its %s is %r, not %r"
                             % (path, key, results.get(key), value))
    return results


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    f = sub.add_parser("fetch", help="download the dataset and record its sha256")
    f.add_argument("--path", default=DEFAULT_PATH)
    r = sub.add_parser("run", help="play the pilot selection, or continue --out")
    r.add_argument("--out", required=True, help="results JSON path; an existing file is continued")
    r.add_argument("--model", required=True)
    r.add_argument("--endpoint", required=True, help="Messages API base URL")
    r.add_argument("--key-file", help="file holding the endpoint's x-api-key")
    r.add_argument("--embed-endpoint", help="Ollama URL for /api/ paths")
    r.add_argument("--judge-model", help="default: --model")
    r.add_argument("--path", default=DEFAULT_PATH)
    r.add_argument("--workdir", help="store directory; default a new temp directory")
    r.add_argument("--libdirs", default=os.environ.get("SCHEME_AGENT_LIBDIRS",
                                                       compare.DEFAULT_LIBDIRS))
    r.add_argument("--only", nargs="+", metavar="ID", help="play only these pilot questions")
    r.add_argument("--setups", nargs="+", choices=compare.SETUPS, default=compare.SETUPS)
    r.add_argument("--run-timeout", type=int, default=RUN_TIMEOUT)
    r.add_argument("--per-type", type=positive, metavar="N",
                   help="play the first N questions of each type, no abstention question")
    r.add_argument("--sessions", type=positive, metavar="N",
                   help="trim each history to N sessions, evidence always kept")
    args = ap.parse_args(argv)
    if args.cmd == "fetch":
        print(json.dumps(fetch(path=args.path, sha256=DATA_SHA256)))
        return 0
    fetch(path=args.path, sha256=DATA_SHA256)
    with open(args.path) as fh:
        questions = select(json.load(fh), args.per_type)
    if args.only:
        unknown = set(args.only) - {q["question_id"] for q in questions}
        if unknown:
            print("not a pilot question: %s" % ", ".join(sorted(unknown)), file=sys.stderr)
            return 2
        questions = [q for q in questions if q["question_id"] in args.only]
    try:
        previous = load_previous(args.out, model=args.model,
                                 judge_model=args.judge_model or args.model,
                                 endpoint=args.endpoint, eval_commit=EVAL_COMMIT,
                                 sessions=args.sessions)
    except ValueError as e:
        print(e, file=sys.stderr)
        return 2
    api_key = None
    if args.key_file:
        with open(args.key_file) as fh:
            api_key = fh.read().strip()
    workdir = args.workdir or tempfile.mkdtemp(prefix="scheme-agent-lme-")
    if os.path.isdir(workdir) and os.listdir(workdir):
        print("workdir is not empty: %s; every graph must start fresh" % workdir,
              file=sys.stderr)
        return 2
    os.makedirs(workdir, exist_ok=True)

    def save(results):
        with open(args.out + ".tmp", "w") as fh:
            json.dump(results, fh, indent=2)
        os.replace(args.out + ".tmp", args.out)

    results = run_pilot(questions, args.endpoint, args.model, args.judge_model or args.model,
                        workdir, args.libdirs, api_key=api_key,
                        embed_endpoint=args.embed_endpoint,
                        log=lambda m: print(m, file=sys.stderr, flush=True),
                        run_timeout=args.run_timeout, on_result=save, setups=args.setups,
                        sessions=args.sessions, previous=previous)
    save(results)
    print(summary_markdown(results), end="")
    return 0


if __name__ == "__main__":
    sys.exit(main())
