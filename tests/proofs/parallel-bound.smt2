; parallel_map_lines (scripts/lib/parallel.sh): 0 <= running <= max_jobs is
; inductive, where running = count - waited. One loop pass waits for a job when
; the pool is full, then starts one. Expect: unsat.
(declare-const count Int)
(declare-const waited Int)
(declare-const max Int)
(define-fun ok ((c Int) (w Int)) Bool (and (<= 0 (- c w)) (<= (- c w) max)))
(define-fun waited2 () Int (ite (>= (- count waited) max) (+ waited 1) waited))
(assert (>= max 1))
(assert (ok count waited))
(assert (not (ok (+ count 1) waited2)))
(check-sat)
