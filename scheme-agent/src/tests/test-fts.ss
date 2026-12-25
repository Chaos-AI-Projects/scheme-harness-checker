;; test-fts.ss
;; The FTS5 query quoting the graph search uses. No Ollama required.

(import (chezscheme)
        (scheme-agent fts)
        (tests test-utils))

(display "=== scheme-agent fts ===\n\n")

(display "Test 1: fts-query quotes each word and ORs them\n")
(assert-equal "two words" (fts-query "KX-702 store") "\"KX-702\" OR \"store\"")
(assert-equal "a quote is doubled" (fts-query "a\"b") "\"a\"\"b\"")
(assert-equal "NUL splits words" (fts-query "a\x0;b") "\"a\" OR \"b\"")
(assert-equal "blank text gives #f" (fts-query "  \t ") #f)
(assert-equal "empty text gives #f" (fts-query "") #f)

(display "\nTest 2: take-at-most\n")
(assert-equal "takes n" (take-at-most '(1 2 3) 2) '(1 2))
(assert-equal "short list whole" (take-at-most '(1 2) 5) '(1 2))
(assert-equal "zero takes none" (take-at-most '(1 2) 0) '())
(assert-equal "negative takes none" (take-at-most '(1 2) -1) '())

(display "\nTest 3: fts-topic-words drops words that name no topic\n")
(assert-equal "function words go" (fts-topic-words "what is the port of the billing server")
              "port billing server")
(assert-equal "case does not matter" (fts-topic-words "The Port IS open") "Port open")
(assert-equal "stock request phrasing goes"
              (fts-topic-words "I'm looking for some help, please: tulips") "tulips")
(assert-equal "a word with punctuation inside stays whole" (fts-topic-words "is W-100 in-stock?")
              "W-100 in-stock?")
(assert-equal "a contraction of function words goes" (fts-topic-words "you're what's don't")
              "")
(assert-equal "a word with one topic part stays" (fts-topic-words "the-port") "the-port")
(assert-equal "bare punctuation goes" (fts-topic-words "tulips -- roses") "tulips roses")
(assert-equal "joining words and negations go" (fts-topic-words "this and that or those not these") "")
(assert-equal "every kind of space splits" (fts-topic-words "tulips\nthe\troses") "tulips roses")
(assert-equal "blank text" (fts-topic-words " ") "")

(display "\nTest 4: fts-topic-tokens gives the distinct runs of letters and digits that name a topic\n")
(assert-equal "compact JSON splits, case folds, a repeat counts once"
              (fts-topic-tokens "{\"Port\":6543,\"host\":\"db1\"} is the port") '("port" "6543" "host" "db1"))
(assert-equal "the last run counts, stopwords do not" (fts-topic-tokens "I'm at the W-100") '("w" "100"))
(assert-equal "blank text" (fts-topic-tokens " -- ") '())

(test-summary)
(test-exit)
