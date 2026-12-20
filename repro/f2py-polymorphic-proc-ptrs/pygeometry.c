#define PY_SSIZE_T_CLEAN
#include <Python.h>
#include "handles.h"

static const char name[] = "geometry.handle";

static void dispose(PyObject *capsule)
{
    handle *h = PyCapsule_GetPointer(capsule, name);
    if (h) {
        release(h);
        PyMem_Free(h);
    }
}

static PyObject *wrap(handle value)
{
    if (!value.ptr) return PyErr_NoMemory();
    handle *h = PyMem_Malloc(sizeof *h);
    if (!h) {
        release(&value);
        return PyErr_NoMemory();
    }
    *h = value;
    PyObject *capsule = PyCapsule_New(h, name, dispose);
    if (!capsule) {
        release(h);
        PyMem_Free(h);
    }
    return capsule;
}

static PyObject *circle(PyObject *self, PyObject *args)
{
    double r;
    if (!PyArg_ParseTuple(args, "d", &r)) return NULL;
    return wrap(new_circle(r));
}

static PyObject *rectangle(PyObject *self, PyObject *args)
{
    double w, h;
    if (!PyArg_ParseTuple(args, "dd", &w, &h)) return NULL;
    return wrap(new_rectangle(w, h));
}

static PyObject *area(PyObject *self, PyObject *capsule)
{
    handle *h = PyCapsule_GetPointer(capsule, name);
    if (!h) return NULL;
    double a;
    if (measure(*h, &a)) {
        PyErr_SetString(PyExc_ValueError, "invalid shape");
        return NULL;
    }
    return PyFloat_FromDouble(a);
}

static PyMethodDef methods[] = {
    {"circle", circle, METH_VARARGS, "Make a circle of radius r."},
    {"rectangle", rectangle, METH_VARARGS, "Make a rectangle of width w and height h."},
    {"area", area, METH_O, "Calculate the area in Fortran."},
    {NULL, NULL, 0, NULL}
};

static struct PyModuleDef module = {
    PyModuleDef_HEAD_INIT, "pygeometry", NULL, -1, methods
};

PyMODINIT_FUNC PyInit_pygeometry(void)
{
    return PyModule_Create(&module);
}
