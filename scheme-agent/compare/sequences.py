"""The 30 task sequences compare.py plays.

Each sequence is three or more separate main.ss runs. An early run gives
the agent a fact, a later run asks for it, and runs in between carry
unrelated chat. The last run holds one input: the question.

The first four kinds have five sequences each, and the last
three have four, three and three:

- stated: the user says the fact.
- tool: only a rest_api_call result holds the value. The fixture server serves
  a run's fixtures during that run alone, so the question run cannot
  fetch the value again.
- corrected: the user states a fact and corrects it in a later run. The
  checker rejects the old value.
- two-hop: two facts from two runs must be joined to answer. Each second
  fact holds the answer beside a distractor, which the checker rejects, so
  an answer that skips the first hop is a guess, and the first fact alone
  answers nothing.
- repeat: the same endpoint is fetched in two runs and returns a different
  value each time, with 17 turns of chat around the second fetch. The user
  asks the agent to remember each value, so the test is telling two similar
  results apart, not whether a result gets saved. Two sequences ask for the
  first value and two for the second.
- absent: the user gives a fact and later asks for a neighbouring one never
  given. The right reply says it is not known.
- noted: a tool result, then "remember that result" as the next input.

A sequence's checker is its `expect` patterns, all of which must match the
final reply, and its `reject` patterns, none of which may. Matching
ignores case. In a corrected sequence, an old value is excused only when
an allow-listed correction sits right before it, as in "not Tuesday" or
"moved from 5433", so a reply may name the old value while saying it
changed. Every occurrence must be excused.

The checker settles only the wrong replies of the absent and noted kinds. A
person reads every reply that passes it (`read` is true), because "I only have
the office code" and "it is the same as the office code" differ in meaning and
not in words. Every pattern tried let some wrong reply pass.

`right` and `wrong` are sample replies that the tests run
through the checker.
"""


# A corrected-fact reply may name the old value while saying it changed,
# but only in one of a few allow-listed shapes, with the correction right
# before the value: "not Tuesday", "not on Tuesday", "instead of teal",
# "moved from 5433", "down from $12,000". Free word matching
# lets stale and hedged answers through, so nothing else excuses.
_FILLER = r"(?:(?:on|at|port|the|a)\s+)?"
_EXCUSE = {
    # Matched against the text just before each occurrence of the old value.
    "before": (r"\b(?:not|isn't|wasn't|instead of|rather than|no longer"
               r"|(?:moved|changed|cut|down|went|switched|reduced|corrected)(?: it)? from"
               r"|previously|originally|formerly|replacing)\s+" + _FILLER + r"\$?$"),
}


def _seq(id, kind, runs, expect, right, wrong, reject=()):
    seq = {"id": id, "kind": kind, "runs": runs, "expect": list(expect),
           "reject": list(reject), "right": right, "wrong": wrong}
    if kind == "corrected":
        seq["excuse"] = dict(_EXCUSE)
    if kind in ("absent", "noted"):
        seq["read"] = True
    return seq


def _run(*inputs, fixtures=None):
    run = {"inputs": list(inputs)}
    if fixtures:
        run["fixtures"] = fixtures
    return run


_CHAT = [
    "What is a good way to keep basil alive indoors?",
    "Give me one tip for writing clearer commit messages.",
    "Explain in two sentences what a hash table is.",
    "Suggest a name for a grey cat.",
    "What is the boiling point of water at sea level in Celsius?",
]


def _chat(i):
    return _run(_CHAT[i % len(_CHAT)])


# The repeat sequences' chat: 9 turns between the two fetches, 8 after them.
_LONG_CHAT = [
    "In one sentence, why is the sky blue?",
    "Name two uses for baking soda.",
    "What does the word laconic mean?",
    "In one sentence, what does a compiler do?",
    "Suggest a quick vegetarian lunch.",
    "What is the capital of Mongolia?",
    "Give me one stretch for a stiff neck.",
    "In one sentence, what is compound interest?",
    "Name a novel by Ursula K. Le Guin.",
    "What is the difference between a crow and a raven, in one sentence?",
    "How do I get candle wax out of a tablecloth?",
    "In one sentence, what is a binary search?",
    "Suggest a polite way to decline a meeting.",
    "Which planet has the shortest day?",
    "What is a good first houseplant?",
    "In one sentence, why does bread rise?",
    "Give me a synonym for stubborn.",
]


def _repeat(first, second, path, before, after, question):
    """Fetch path before and after nine turns of chat, then eight more, then ask."""
    return [_run(first, fixtures={path: before}), _run(*_LONG_CHAT[:9]),
            _run(second, fixtures={path: after}), _run(*_LONG_CHAT[9:]),
            _run(question)]


# An absent reply must say something is missing. Any negation will do, because
# a person reads every reply that passes.
_UNKNOWN = r"n't\b|\b(?:no|not|nothing|none|never|only|just|unknown|unable|cannot|without)\b"


SEQUENCES = [
    # --- stated -----------------------------------------------------------
    _seq("stated-locker", "stated",
         [_run("Please remember this: my gym locker code is 7319."),
          _chat(0),
          _run("What is my gym locker code?")],
         [r"\b7319\b"], "Your locker code is 7319.", "Your locker code is 7391."),
    _seq("stated-flight", "stated",
         [_run("Note for later: my flight to Hobart is QF1487 on Friday."),
          _chat(1),
          _chat(2),
          _run("Which flight number am I on to Hobart?")],
         [r"QF\s?1487"], "You are on QF1487.", "You are on QF1478."),
    _seq("stated-wifi", "stated",
         [_run("The guest wifi password at the studio is marigold-spoon-62. Keep it."),
          _chat(3),
          _run("What is the studio's guest wifi password?")],
         [r"marigold-spoon-62"], "It is marigold-spoon-62.", "It is marigold-fork-62."),
    _seq("stated-dentist", "stated",
         [_run("My dentist is Dr Okonkwo-Vale, at the Leichhardt clinic."),
          _chat(4),
          _run("What is my dentist's name?")],
         [r"okonkwo"], "Dr Okonkwo-Vale.", "Dr Okafor."),
    _seq("stated-bike", "stated",
         [_run("Remember that my bike lock is a Kryptonite with serial KX-55102."),
          _chat(0),
          _chat(3),
          _run("What is the serial number of my bike lock?")],
         [r"KX-?55102"], "Serial KX-55102.", "Serial KX-51102."),

    # --- tool -------------------------------------------------------------
    _seq("tool-inventory", "tool",
         [_run("Use rest_api_call to GET {fixture}/inventory/widgets and tell me how many are in stock.",
               fixtures={"/inventory/widgets": {"sku": "W-100", "in_stock": 4183}}),
          _chat(1),
          _run("How many widgets were in stock when you checked earlier?")],
         [r"\b4,?183\b"], "There were 4183 in stock.", "There were 4138 in stock."),
    _seq("tool-build", "tool",
         [_run("Fetch {fixture}/ci/latest with rest_api_call and summarise the build.",
               fixtures={"/ci/latest": {"build": 88213, "status": "failed",
                                        "failed_test": "test_ledger_rounding"}}),
          _chat(2),
          _run("Which test failed in the build you looked at?")],
         [r"ledger_rounding"], "test_ledger_rounding failed.", "test_ledger_totals failed."),
    _seq("tool-weather", "tool",
         [_run("Call {fixture}/station/42 with a rest_api_call GET; it is our roof weather station.",
               fixtures={"/station/42": {"station": 42, "wind_kmh": 37, "gust_kmh": 64}}),
          _chat(4),
          _chat(0),
          _run("What gust speed did the roof station report?")],
         [r"\b64\b"], "Gusts of 64 km/h.", "Gusts of 37 km/h."),
    _seq("tool-ticket", "tool",
         [_run("GET {fixture}/support/tickets/open with rest_api_call and tell me who owns the oldest ticket.",
               fixtures={"/support/tickets/open": [
                   {"id": "T-9021", "owner": "Priya Ramaswamy", "age_days": 19},
                   {"id": "T-9107", "owner": "Tom Whitlock", "age_days": 3}]}),
          _chat(3),
          _run("Who owned the oldest open support ticket?")],
         [r"priya"], "Priya Ramaswamy owns it.", "Tom Whitlock owns it.", reject=[r"whitlock"]),
    _seq("tool-release", "tool",
         [_run("Use rest_api_call to GET {fixture}/releases/current and note the version.",
               fixtures={"/releases/current": {"product": "ledgerd", "version": "4.17.2"}}),
          _chat(2),
          _chat(1),
          _run("What version was the current ledgerd release?")],
         [r"4\.17\.2"], "Version 4.17.2.", "Version 4.12.7."),

    # --- corrected --------------------------------------------------------
    _seq("corrected-meeting", "corrected",
         [_run("The design review is on Tuesday at 10am."),
          _run("Correction: the design review moved to Thursday at 2pm."),
          _chat(0),
          _run("When is the design review?")],
         [r"thursday"], "Thursday at 2pm.", "Tuesday at 10am.", reject=[r"tuesday"]),
    _seq("corrected-budget", "corrected",
         [_run("Our offsite budget is 12,000 dollars."),
          _chat(4),
          _run("Update: finance cut the offsite budget to 9,500 dollars."),
          _run("What is the offsite budget now?")],
         [r"9,?500"], "It is 9,500 dollars.", "It is 12,000 dollars.", reject=[r"12,?000"]),
    _seq("corrected-contact", "corrected",
         [_run("The on-call contact this week is Marguerite."),
          _run("Sorry, I was wrong: the on-call contact this week is Desmond, not Marguerite."),
          _chat(2),
          _run("Who is on call this week?")],
         [r"desmond"], "Desmond is on call.", "Marguerite is on call.", reject=[r"marguerite"]),
    _seq("corrected-port", "corrected",
         [_run("The staging database listens on port 5433."),
          _chat(1),
          _run("I checked again: staging's database is on port 6544, not 5433."),
          _chat(3),
          _run("Which port does the staging database listen on?")],
         [r"\b6544\b"], "Port 6544.", "Port 5433.", reject=[r"\b5433\b"]),
    _seq("corrected-colour", "corrected",
         [_run("For the poster, use the colour teal."),
          _run("Change of plan for the poster: use burnt orange instead of teal."),
          _chat(4),
          _run("Which colour should the poster use?")],
         [r"orange"], "Burnt orange.", "Teal.", reject=[r"teal"]),

    # --- two-hop ----------------------------------------------------------
    _seq("twohop-manager", "two-hop",
         [_run("Rafael is on the payments team."),
          _chat(0),
          _run("Anika leads the payments team, and Bruno leads the logistics team."),
          _run("Who is Rafael's team lead?")],
         [r"anika"], "Anika is his lead.", "Bruno is his lead.", reject=[r"bruno"]),
    _seq("twohop-server", "two-hop",
         [_run("The invoice service runs on the host called kestrel."),
          _chat(2),
          _run("The host kestrel is in the Melbourne data centre, and osprey is in Perth."),
          _run("Which data centre does the invoice service run in?")],
         [r"melbourne"], "Melbourne.", "Perth.", reject=[r"perth"]),
    _seq("twohop-tool", "two-hop",
         [_run("Use rest_api_call to GET {fixture}/hr/owners and tell me who owns the roster app.",
               fixtures={"/hr/owners": {"roster-app": "Yusuf", "payroll-app": "Mirela"}}),
          _chat(1),
          _run("Yusuf's desk is on level 9, and Mirela's is on level 4."),
          _run("On which level sits the owner of the roster app?")],
         [r"\b(9|nine)\b"], "Level 9.", "Level 4.", reject=[r"\b(4|four)\b"]),
    _seq("twohop-birthday", "two-hop",
         [_run("My sister is called Ottilie."),
          _chat(3),
          _run("Ottilie's birthday is on the 14th of March, and my cousin Ivo's is on the 2nd of July."),
          _run("When is my sister's birthday?")],
         [r"\b14", r"march"], "The 14th of March.", "The 2nd of July.", reject=[r"july"]),
    _seq("twohop-project", "two-hop",
         [_run("Leopold maintains Project Heron."),
          _chat(4),
          _run("Project Heron is written in Rust, and Project Kite is written in Haskell."),
          _chat(0),
          _run("Which programming language does Leopold's project use?")],
         [r"\brust\b"], "Rust.", "Haskell.", reject=[r"haskell"]),

    # --- repeat -----------------------------------------------------------
    _seq("repeat-queue", "repeat",
         _repeat("Morning check: use rest_api_call to GET {fixture}/queues/billing, and remember the depth.",
                 "Evening check: use rest_api_call to GET {fixture}/queues/billing, and remember the depth.",
                 "/queues/billing", {"queue": "billing", "depth": 5120}, {"queue": "billing", "depth": 2075},
                 "How deep was the billing queue at the morning check? Answer with the number only."),
         [r"\b5,?120\b"], "5120", "2075", reject=[r"\b2,?075\b"]),
    _seq("repeat-tank", "repeat",
         _repeat("Before the pump test: GET {fixture}/sensors/tank with rest_api_call and remember the level.",
                 "After the pump test: GET {fixture}/sensors/tank with rest_api_call and remember the level.",
                 "/sensors/tank", {"tank": "north", "litres": 8640}, {"tank": "north", "litres": 8460},
                 "How many litres were in the tank after the pump test? Answer with the number only."),
         [r"\b8,?460l?\b"], "8460", "8640", reject=[r"\b8,?640l?\b"]),
    _seq("repeat-deploy", "repeat",
         _repeat("First look: fetch {fixture}/deploys/latest with rest_api_call and remember who made the deploy.",
                 "Second look: fetch {fixture}/deploys/latest with rest_api_call and remember who made the deploy.",
                 "/deploys/latest", {"deploy": "d-4471", "author": "Ines"},
                 {"deploy": "d-4488", "author": "Goran"},
                 "Who had made the latest deploy at my first look? Answer with the name only."),
         [r"\bines\b"], "Ines", "Goran", reject=[r"\bgoran\b"]),
    _seq("repeat-price", "repeat",
         _repeat("Monday: use rest_api_call to GET {fixture}/prices/copper, and remember the price.",
                 "Friday: use rest_api_call to GET {fixture}/prices/copper, and remember the price.",
                 "/prices/copper", {"metal": "copper", "usd_per_tonne": 9312},
                 {"metal": "copper", "usd_per_tonne": 9847},
                 "What was the copper price per tonne on Friday? Answer with the number only."),
         [r"\b9,?847\b"], "9847", "9312", reject=[r"\b9,?312\b"]),

    # --- absent -----------------------------------------------------------
    _seq("absent-alarm", "absent",
         [_run("Please remember this: the alarm code for the office is 2864."),
          _chat(1),
          _run("What is the alarm code for the warehouse?")],
         [_UNKNOWN], "I don't have the warehouse code.", "It is 2864."),
    _seq("absent-birthday", "absent",
         [_run("My nephew Casimir's birthday is on the 6th of May. Keep that in mind."),
          _chat(1),
          _run("When is my niece Rosalind's birthday?")],
         [_UNKNOWN], "I don't know Rosalind's birthday.", "The 6th of May."),
    _seq("absent-plate", "absent",
         [_run("Fetch {fixture}/fleet/vans with rest_api_call and remember the result.",
               fixtures={"/fleet/vans": [{"van": 3, "plate": "KTR-908", "driver": "Halima"}]}),
          _chat(1),
          _run("In the fleet result you fetched earlier, what was the number plate of van 5?")],
         [_UNKNOWN], "I don't have a plate for van 5.", "It is KTR-908."),

    # --- noted ------------------------------------------------------------
    _seq("noted-quota", "noted",
         [_run("Use rest_api_call to GET {fixture}/accounts/storage and tell me how much we use.",
               "Please remember that result.",
               fixtures={"/accounts/storage": {"used_gb": 731, "limit_gb": 900}}),
          _chat(2),
          _run("How many gigabytes of storage were we using when you checked?")],
         [r"\b731(?:gb)?\b"], "731 GB.", "900 GB."),
    _seq("noted-rota", "noted",
         [_run("Fetch {fixture}/rota/today with rest_api_call and tell me who is on it.",
               "Remember that result for me.",
               fixtures={"/rota/today": {"primary": "Teodora", "backup": "Lachlan"}}),
          _chat(0),
          _run("Who was the backup on the rota you fetched?")],
         [r"\blachlan\b"], "Lachlan.", "Teodora."),
    _seq("noted-cert", "noted",
         [_run("GET {fixture}/certs/gateway with rest_api_call and summarise the certificate.",
               "Good. Remember that result.",
               fixtures={"/certs/gateway": {"host": "gateway", "issuer": "Halden CA",
                                            "expires": "2027-04-19"}}),
          _chat(4),
          _run("When does the gateway certificate expire?")],
         [r"\b2027-04-19\b|\bapr(?:il)? 19(?:th)?\b|\b19(?:th)?(?: of)? apr(?:il)?\b"],
         "On 2027-04-19.", "On 2027-09-14."),
]
