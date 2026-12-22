; dependency_update_status (check-component-version.sh) was cut from eleven tests
; to eight. Same answer for every input with a stable release, given only that
; version_gte is reflexive and that a stable version is always allowed.
; Expect: unsat.
(declare-datatypes () ((Status missing failed current cooldown update)))
(declare-sort Version)
(declare-const none Version)            ; the empty string
(declare-const c Version)               ; current
(declare-const e Version)               ; latest eligible
(declare-const o Version)               ; latest overall
(declare-fun gte (Version Version) Bool)
(declare-fun prerelease (Version) Bool)
(declare-fun allowed (Version) Bool)
(assert (forall ((x Version)) (gte x x)))
(assert (forall ((x Version)) (=> (not (prerelease x)) (allowed x))))
(assert (distinct o none))
(define-fun before () Status
  (ite (= c none) missing
  (ite (= c o) current
  (ite (= e none) cooldown
  (ite (and (prerelease c) (not (allowed c))) update
  (ite (gte c o) current
  (ite (and (distinct e none) (gte c e)) (ite (distinct e o) cooldown current)
  (ite (and (distinct e none) (distinct c e)) update
  (ite (and (distinct e none) (distinct e o)) cooldown update)))))))))
(define-fun after () Status
  (ite (= c none) missing
  (ite (= c o) current
  (ite (= e none) cooldown
  (ite (not (allowed c)) update
  (ite (gte c o) current
  (ite (gte c e) cooldown update)))))))
(assert (distinct before after))
(check-sat)
