import os
import tomllib

from crossplatform_fixture import path_list
from crossplatform_fixture.toml_output import as_toml


def test_path_list_joins_with_this_platforms_separator():
    assert path_list('a', 'b') == f'a{os.pathsep}b'


def test_as_toml_writes_what_tomllib_reads_back():
    assert tomllib.loads(as_toml({'name': 'fixture'})) == {'name': 'fixture'}
