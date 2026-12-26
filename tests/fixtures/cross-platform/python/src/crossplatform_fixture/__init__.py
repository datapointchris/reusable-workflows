"""The package cross-platform.yml's python stack tests, builds and imports."""

import os


def path_list(*paths: str) -> str:
    """Join paths the way this platform's PATH joins them."""
    return os.pathsep.join(paths)
