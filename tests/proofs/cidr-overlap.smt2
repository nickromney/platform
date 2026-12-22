; cidrOverlap (apps/subnetcalc): "either contains the other's network address"
; is the same as "the two ranges share an address". Holds because both ranges are
; aligned power-of-two blocks. Expect: unsat.
(declare-const a (_ BitVec 32))
(declare-const b (_ BitVec 32))
(declare-const ma (_ BitVec 32))
(declare-const mb (_ BitVec 32))
(define-fun mask ((m (_ BitVec 32))) Bool (= (bvand (bvnot m) (bvadd (bvnot m) #x00000001)) #x00000000))
(define-fun contains ((n (_ BitVec 32)) (m (_ BitVec 32)) (x (_ BitVec 32))) Bool (= (bvand x m) n))
(assert (and (mask ma) (mask mb) (= (bvand a ma) a) (= (bvand b mb) b)))
(define-fun shares () Bool (exists ((x (_ BitVec 32))) (and (contains a ma x) (contains b mb x))))
(assert (not (= (or (contains a ma b) (contains b mb a)) shares)))
(check-sat)
