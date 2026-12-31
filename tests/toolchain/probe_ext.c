#define PY_SSIZE_T_CLEAN
#include <Python.h>
#include <windows.h>
#ifndef _M_X64
#error Missing the x64 toolchain
#endif

static PyObject *one(PyObject *self, PyObject *args) {
    return PyLong_FromLong(1);
}

static PyMethodDef functions[] = {
    {"one", one, METH_NOARGS, "Return one."},
    {NULL, NULL, 0, NULL}
};

static struct PyModuleDef module = {
    PyModuleDef_HEAD_INIT, "probe_ext", NULL, -1, functions
};

PyMODINIT_FUNC PyInit_probe_ext(void) {
    return PyModule_Create(&module);
}
