import os
import pathlib
import subprocess
import sys
import sysconfig
import tempfile

prefix = pathlib.Path(sys.prefix)
assert prefix.samefile(os.environ["LAB_PREFIX"])
assert prefix.samefile(os.environ["CONDA_PREFIX"])
assert os.environ["CONDA_SHLVL"] == "1"
assert os.environ["VSCMD_ARG_TGT_ARCH"] in ("x64", "amd64")
assert os.environ["INCLUDE"] and os.environ["LIB"]
assert prefix.samefile(pathlib.Path(sysconfig.get_path("include")).parent)
assert pathlib.Path(tempfile.gettempdir()).samefile(pathlib.Path.cwd().parent / "temp")
with tempfile.TemporaryDirectory() as target:
    subprocess.run(
        ["cl.exe", "/nologo", "/Zs", "/I" + sysconfig.get_path("include"),
         str(pathlib.Path(__file__).resolve().with_name("probe_ext.c"))],
        cwd=target, check=True
    )
print("PASS-PAIR")
