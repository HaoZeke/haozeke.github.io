from math import isclose, pi

import pygeometry as g

c = g.circle(5)
b = g.rectangle(3, 4)
print(f"circle {g.area(c):.6f}, rectangle {g.area(b):.6f}")
assert isclose(g.area(c), 25 * pi, rel_tol=1e-14)
assert g.area(b) == 12
alias = c
del c
assert isclose(g.area(alias), 25 * pi, rel_tol=1e-14)

try:
    g.area(5)
except ValueError:
    pass
else:
    raise AssertionError("expected a geometry capsule")
