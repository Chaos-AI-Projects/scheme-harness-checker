;; HC-134: Chez runs system here, but a vector reads as data.
(define (f) `#(1 ,(system "ls")))
