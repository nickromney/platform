; subnetInfoIPv4 (apps/subnetcalc): for every network, prefix up to /30 and mode,
; the usable range lies inside the subnet and usable_addresses is its size.
; Expect: sat (the old code, no size guard), then unsat (the guard, no counterexample).
(declare-const net (_ BitVec 32))
(declare-const total (_ BitVec 64))
(declare-const offset (_ BitVec 32))
(define-fun wide ((x (_ BitVec 32))) (_ BitVec 64) ((_ zero_extend 32) x))
(define-fun broadcast () (_ BitVec 32) (bvsub (bvadd net ((_ extract 31 0) total)) #x00000001))
(define-fun first () (_ BitVec 32) (bvadd net offset))
(define-fun last () (_ BitVec 32) (bvsub broadcast #x00000001))
(define-fun usable () (_ BitVec 64) (bvsub (bvsub total (wide offset)) #x0000000000000001))
; total is a power of two from 2^2 (/30) to 2^32 (/0); net is aligned to it.
(assert (= (bvand total (bvsub total #x0000000000000001)) #x0000000000000000))
(assert (and (bvuge total #x0000000000000004) (bvule total #x0000000100000000)))
(assert (= (bvand (wide net) (bvsub total #x0000000000000001)) #x0000000000000000))
(assert (or (= offset #x00000001) (= offset #x00000002) (= offset #x00000004)))
(assert (not (and (bvule net first) (bvule first last) (bvult last broadcast)
  (= usable (bvadd (bvsub (wide last) (wide first)) #x0000000000000001)))))
(check-sat)
(assert (bvuge total (bvadd (wide offset) #x0000000000000002)))
(check-sat)
