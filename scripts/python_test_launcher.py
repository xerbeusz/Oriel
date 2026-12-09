"""Build executable shell fixtures that run with the tests' selected Python."""
import shlex
import sys


def python_launcher(source):
    return "#!/bin/sh\nexec " + shlex.join([sys.executable, "-c", source]) + ' "$@"\n'
