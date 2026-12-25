"""Exercise the examples in Bridging Fortran & Python with a built NumPy fork."""

import argparse
import importlib
import subprocess
import sys
from math import isclose, pi
from pathlib import Path

import numpy as np


def expect_error(exception, call):
    try:
        call()
    except exception as error:
        print(f"{type(error).__name__}: {error}")
    else:
        raise AssertionError(f"Expected {exception.__name__}")


def alloc_member(m):
    v = m.datavec(tag=3)
    assert v.values is None
    v.values = np.array([1, 2, 3], dtype=np.float32)
    a = v.values
    a[0] = -10
    assert v.values[0] == 1
    v.values = None
    assert v.values is None
    print(a, v.values)


def alloc_member_nd(m):
    a = m.matrix(rows=2, cols=3)
    assert a.data is None
    x = np.array([[1., 2., 3.], [4., 5., 6.]], order="F")
    a.data = x
    print(a.data, a.data.shape, a.data.ravel(order="F"))
    np.testing.assert_array_equal(a.data, x)
    a.data = np.ones((3, 4), order="F")
    print(a.rows, a.cols, a.data.shape)
    assert (a.rows, a.cols, a.data.shape) == (2, 3, (3, 4))
    a.data = None
    assert a.data is None


def pointer_member(m):
    p = m.dataview(label=42)
    assert p.view is None
    m.attach_view(p)
    saved = p.view
    np.testing.assert_array_equal(saved, [10, 20, 30, 40, 50])
    expect_error(AttributeError, lambda: setattr(p, "view", saved))
    m.detach_view(p)
    assert p.view is None
    print(saved, p.view)


def deferred_char(m):
    d = m.nameditem(item_id=42)
    assert d.label is None
    for s in ("short", "a much longer string", "x", None):
        d.label = s
        assert d.label == s
        print(repr(d.label))
    d.label = ""
    print("empty", repr(d.label))


def finalizer(m):
    counter = m.finalizer_mod
    counter.reset_finalize_count()
    t = m.tracked(value=42)
    alias = t
    del t
    print(alias.value, counter.get_finalize_count())
    assert (alias.value, counter.get_finalize_count()) == (42, 0)
    del alias
    print(counter.get_finalize_count())
    assert counter.get_finalize_count() == 1


def generic_tbp(m):
    s = m.scaler(value=2.0)
    s.scale(3)
    print(s.value)
    assert s.value == 6.0
    s.scale(2.5)
    print(s.value)
    assert s.value == 15.0
    expect_error(TypeError, lambda: s.scale("2"))


def parameterized_kind(m):
    a = m.realvec(x=1.23456789012345)
    b = m.realvec(k=4, x=1.23456789012345)
    print(a.k, a.x, b.k, b.x)
    assert (a.k, b.k) == (8, 4)
    assert a.x == 1.23456789012345
    assert b.x == float(np.float32(a.x))


def parameterized_kind_no_default(m):
    expect_error(TypeError, lambda: m.genericvec(x=1.0))
    v = m.genericvec(k=8, x=1.0, y=2.0, z=3.0)
    print(v.k, v.x, v.y, v.z)
    assert (v.k, v.x, v.y, v.z) == (8, 1., 2., 3.)


def parameterized_len(m):
    v = m.flexvec(n=3, scale=2.5)
    v.data = np.array([1., 2., 3.])
    print(v.n, v.scale, v.data)
    np.testing.assert_array_equal(v.data, [1., 2., 3.])
    assert v.n == 3
    expect_error(AttributeError, lambda: setattr(v, "n", 4))


def inheritance_opaque(m):
    e = m.electron(mass=1., charge=-1, spin=0.5, shell_num=2)
    print(isinstance(e, m.particle), isinstance(e, m.chargedparticle))
    assert isinstance(e, m.chargedparticle)
    assert isinstance(e, m.particle)
    assert (e.mass, e.charge, e.spin, e.shell_num) == (1., -1, 0.5, 2)


def operator_overload(m):
    a = m.vec2(x=1., y=2.)
    b = m.vec2(x=3., y=4.)
    print((a + b).x, (a + b).y, (a + b) - b == a)
    assert (a + b).x == 4 and (a + b).y == 6
    assert (a + b) - b == a
    expect_error(TypeError, lambda: a + 1)


def abstract_type(m):
    expect_error(TypeError, m.baseshape)
    c = m.disk(area=0., radius=3.)
    assert isinstance(c, m.baseshape)
    c.compute_area()
    print(c.area)
    assert isclose(c.area, 9 * pi)


def polymorphic_dispatch(m):
    c = m.circle(radius=5.)
    r = m.rectangle(width=3., height=4.)
    s = m.shape(area=7.)
    print(isinstance(c, m.shape), c.area)
    assert isinstance(c, m.shape)
    for item in (c, r, s):
        m.compute_area(item)
        print(m.get_area(item))
    assert isclose(m.get_area(c), 25 * pi, rel_tol=1e-6)
    assert r.area == 12 and s.area == 7
    expect_error(TypeError, lambda: m.get_area(1.0))


def proc_pointer_comp(m):
    o = m.with_proc_ptr(id=1)
    print(m.apply_func(o, 3.))
    assert m.apply_func(o, 3.) == 0
    expect_error(TypeError, lambda: o.func(3.))
    m.set_func_square(o)
    print(o.func(3.))
    assert o.func(3.) == 9
    m.set_func_double(o)
    print(o.func(x=3.))
    assert o.func(x=3.) == 6


def proc_pointer_pass(m):
    c = m.named_counter(id=7)
    expect_error(TypeError, lambda: c.step(1))
    m.arm(c)
    c.step(3)
    print(c.id, c.n, c.check(True, 1.), c.check(False, 1.))
    assert (c.id, c.n) == (7, 3)
    assert (c.check(True, 1.), c.check(False, 1.)) == (1, 0)


def iso_env_type(m):
    a, b = m.precise_point(), m.precise_point()
    m.set_point(a, 1, 0., 0., 0.)
    m.set_point(b, 2, 3., 4., 0.)
    c = m.big_counter(count=2**40)
    print(m.point_distance(a, b), c.count)
    assert m.point_distance(a, b) == 5
    assert c.count == 2**40


def private_member(m):
    a = m.with_private()
    m.set_hidden(a, 3, 1.5)
    print(hasattr(a, "hidden_x"), a.visible_z, m.get_hidden(a))
    assert not hasattr(a, "hidden_x")
    assert not hasattr(a, "hidden_y")
    assert a.visible_z == 42 and m.get_hidden(a) == (3, 1.5)
    b = m.mixed_access()
    assert not hasattr(b, "priv_b") and m.sum_mixed(b) == 6


def defined_io(m):
    p = m.formatted_point(x=1.5, y=2.5, z=3.5)
    print(p, repr(p))
    assert str(p) == "point(  1.50,   2.50,   3.50)"
    q = m.formatted_point.from_string("4 5 6")
    assert (q.x, q.y, q.z) == (4, 5, 6)
    expect_error(ValueError, lambda: m.formatted_point.from_string(str(p)))
    assert str(m.long_record(n=100000)) == "x" * 100000


def coarray_component(m):
    p = m.plain()
    m.bump(p)
    print(hasattr(m, "field"), p.n)
    assert not hasattr(m, "field") and p.n == 1


def unlimited_poly(m):
    c = m.container()
    items = (5, np.float32(2.5), 2.5, np.int64(5), True, m.container())
    for item, tag in zip(items, (1, 2, -1, -1, -1, -1), strict=True):
        m.store_value(c, item)
        print(repr(item), c.stored_tag)
        assert c.stored_tag == tag
    assert (c.stored_int, c.stored_real) == (5, 2.5)
    expect_error(TypeError, lambda: m.store_value(c, "text"))
    expect_error(OverflowError, lambda: m.store_value(c, 2**40))


parts = {
    6: (alloc_member, alloc_member_nd),
    7: (pointer_member, deferred_char),
    8: (finalizer, generic_tbp),
    9: (parameterized_kind, parameterized_kind_no_default, parameterized_len),
    10: (inheritance_opaque, operator_overload, abstract_type),
    11: (polymorphic_dispatch, proc_pointer_comp, proc_pointer_pass,
         iso_env_type, private_member),
    12: (defined_io, coarray_component, unlimited_poly),
}
flags = {"coarray_component": ["--f90flags=-fcoarray=single"]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("numpy", type=Path, help="source tree for the installed NumPy")
    parser.add_argument("--part", type=int, choices=parts)
    args = parser.parse_args()
    if not __debug__:
        parser.error("These examples require Python assertions")
    sources = args.numpy.resolve() / "numpy/f2py/tests/src/derived_types"
    sys.path.insert(0, str(Path.cwd()))
    print(np.__version__, np.__file__)
    for part in ([args.part] if args.part else parts):
        for check in parts[part]:
            name = check.__name__
            print(f"Part {part} / {name}", flush=True)
            subprocess.run([
                sys.executable, "-m", "numpy.f2py", "-c", str(sources / f"{name}.f90"),
                "-m", name, "--backend", "meson", "--build-dir", f"build-{name}",
                *flags.get(name, []),
            ], check=True)
            check(importlib.import_module(name))


if __name__ == "__main__":
    main()
