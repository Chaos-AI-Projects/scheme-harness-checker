;; fts.ss
;; FTS5 query quoting, and taking a ranking's first k, for the graph
;; search. fts-topic-words drops the words that name no topic, and
;; fts-topic-tokens splits text further, into runs of letters and digits.

(library (scheme-agent fts)
  (export fts-query
          fts-topic-words
          fts-topic-tokens
          take-at-most)
  (import (chezscheme)
          (scheme-agent util))

  (define (take-at-most lst n)
    (if (or (<= n 0) (null? lst))
        '()
        (cons (car lst) (take-at-most (cdr lst) (- n 1)))))

  ;; Each word, split on whitespace or NUL, becomes an FTS5 string with its
  ;; quotes doubled, so no user text is read as FTS syntax. Words are OR-ed.
  ;; Returns #f when the text holds no words.
  (define (fts-query text)
    (let loop ((cs (string->list text)) (word '()) (words '()))
      (define (flush)
        (if (null? word)
            words
            (cons (string-append "\"" (list->string (reverse word)) "\"") words)))
      (cond ((null? cs)
             (let ((ws (reverse (flush))))
               (and (pair? ws) (string-join ws " OR "))))
            ;; NUL would end the query string on the C side.
            ((or (char-whitespace? (car cs)) (char=? (car cs) #\nul))
             (loop (cdr cs) '() (flush)))
            ((char=? (car cs) #\") (loop (cdr cs) (cons #\" (cons #\" word)) words))
            (else (loop (cdr cs) (cons (car cs) word) words)))))

  ;; Words that say nothing about a message's topic: English function
  ;; words, the pieces contractions leave (I'm -> i, m), and the words of
  ;; asking and thanking. Two inputs that share only these are not related.
  (define stopwords
    (let ((h (make-hashtable string-hash string=?)))
      (for-each
       (lambda (w) (hashtable-set! h (symbol->string w) #t))
       '(a an the this that these those there here
         i me my mine myself you your yours yourself he him his she her hers it its
         we us our ours they them their theirs one ones
         am is are was were be been being do does did doing done have has had having
         can could will would shall should may might must
         and or but nor so if then than because as while though although
         of in on at by for with about from to into onto over under up down out off
         between through during before after again also just only very too really
         not no yes ok any some all both each every few more most much many other such own same
         what which who whom whose when where why how
         s t m re ve ll d don doesn didn isn aren wasn weren won wouldn couldn shouldn can cannot
         please thanks thank hi hello hey sorry sure
         want wants wanted need needs needed like help know think thought tell ask asking
         look looking looks find give get getting got go going let make trying try
         wondering remember recommend recommendations recommendation
         suggest suggestions suggestion advice tips ideas))
      h))

  ;; text's words that are not stopwords, in order, joined by one space. A
  ;; word goes when it holds a stopword in every run of letters and digits,
  ;; or no letter or digit at all; any other word stays whole.
  (define (fts-topic-words text)
    (define (topic? w)
      (let loop ((cs (string->list w)) (run '()))
        (define (run-topic?)
          (and (pair? run)
               (not (hashtable-ref stopwords (string-downcase (list->string (reverse run))) #f))))
        (cond ((null? cs) (run-topic?))
              ((or (char-alphabetic? (car cs)) (char-numeric? (car cs)))
               (loop (cdr cs) (cons (car cs) run)))
              (else (or (run-topic?) (loop (cdr cs) '()))))))
    (let loop ((cs (string->list text)) (word '()) (words '()))
      (define (flush)
        (let ((w (list->string (reverse word))))
          (if (topic? w) (cons w words) words)))
      (cond ((null? cs) (string-join (reverse (flush)) " "))
            ((char-whitespace? (car cs)) (loop (cdr cs) '() (flush)))
            (else (loop (cdr cs) (cons (car cs) word) words)))))

  ;; text's distinct runs of letters and digits that are not stopwords, in
  ;; lower case, in order. Counting whole words instead would make one word
  ;; of a line of compact JSON.
  (define (fts-topic-tokens text)
    (let ((seen (make-hashtable string-hash string=?)))
      (let loop ((cs (string->list text)) (run '()) (tokens '()))
        (define (flush)
          (let ((t (string-downcase (list->string (reverse run)))))
            (if (or (null? run) (hashtable-ref stopwords t #f) (hashtable-ref seen t #f))
                tokens
                (begin (hashtable-set! seen t #t) (cons t tokens)))))
        (cond ((null? cs) (reverse (flush)))
              ((or (char-alphabetic? (car cs)) (char-numeric? (car cs)))
               (loop (cdr cs) (cons (car cs) run) tokens))
              (else (loop (cdr cs) '() (flush)))))))

  )
