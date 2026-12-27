import tomllib

from crossplatform_fixture.toml_output import as_toml


def test_as_toml_writes_what_tomllib_reads_back():
    assert tomllib.loads(as_toml({'name': 'fixture'})) == {'name': 'fixture'}
