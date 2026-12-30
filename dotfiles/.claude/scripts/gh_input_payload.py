"""Read the JSON body a `gh api ... --input <file>` command will send.

Shared by outbound-path-guard.py and review-approve-gate.py, which both need to
inspect a body that lives in a file rather than in the command.

Only a single, simple `gh api` invocation is accepted. With a shell operator or
expansion in the command, the file could be rewritten between the hook reading
it and gh sending it, or the path gh receives could differ from the one parsed
here. Anything else raises PayloadError so callers can fail closed.
"""
import json
import os
import shlex
from dataclasses import dataclass

MAX_PAYLOAD_BYTES = 1_000_000

# Outside quotes these end or chain a command, redirect, or start a subshell.
SHELL_OPERATOR_TOKENS = frozenset(
    ("|", "||", "&", "&&", ";", ";;", "<", ">", ">>", "<<", "<<<", "(", ")", ">&", "<&", "&>", "|&"))
# Expanded by the shell even inside double quotes; a newline separates commands.
UNSAFE_RAW_CHARACTERS = ("$", "`", "\n", "\r")


class PayloadError(Exception):
    pass


@dataclass(frozen=True)
class InputPayload:
    path_argument: str
    other_arguments: tuple
    payload: dict


def _tokenize(command):
    for character in UNSAFE_RAW_CHARACTERS:
        if character in command:
            raise PayloadError(
                f"the command contains {character!r}; post with a single plain "
                "`gh api ... --input <file>` call and build the file in a separate step")
    lexer = shlex.shlex(command, posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    try:
        tokens = list(lexer)
    except ValueError as error:
        raise PayloadError(f"the command can't be parsed ({error})") from error
    operators = [token for token in tokens if token in SHELL_OPERATOR_TOKENS]
    if operators:
        raise PayloadError(
            f"the command chains or redirects ({' '.join(operators)}); run the "
            "`gh api ... --input <file>` call on its own")
    return tokens


def _split_input_argument(arguments):
    input_positions = [
        index for index, argument in enumerate(arguments)
        if argument == "--input" or argument.startswith("--input=")]
    if len(input_positions) != 1:
        raise PayloadError("expected exactly one --input argument")
    index = input_positions[0]
    argument = arguments[index]
    if argument == "--input":
        if index + 1 >= len(arguments):
            raise PayloadError("--input has no file argument")
        path_argument = arguments[index + 1]
        other_arguments = arguments[:index] + arguments[index + 2:]
    else:
        path_argument = argument[len("--input="):]
        other_arguments = arguments[:index] + arguments[index + 1:]
    if path_argument in ("", "-"):
        raise PayloadError("--input reads stdin, which can't be scanned")
    return path_argument, other_arguments


def _reject_field_flags(arguments):
    for argument in arguments:
        if argument in ("--field", "--raw-field") or argument.startswith(
                ("--field=", "--raw-field=")):
            raise PayloadError("--input can't be combined with --field/--raw-field")
        if argument.startswith(("-f", "-F")) and not argument.startswith("--"):
            raise PayloadError("--input can't be combined with -f/-F fields")


def _resolve(path_argument, cwd):
    path = os.path.expanduser(path_argument)
    if not os.path.isabs(path):
        if not cwd:
            raise PayloadError(f"relative --input path {path_argument!r} with no working directory")
        path = os.path.join(cwd, path)
    return path


def _load(path, path_argument):
    if not os.path.isfile(path):
        raise PayloadError(f"--input file {path_argument!r} doesn't exist or isn't a regular file")
    if os.path.getsize(path) > MAX_PAYLOAD_BYTES:
        raise PayloadError(f"--input file {path_argument!r} is larger than {MAX_PAYLOAD_BYTES} bytes")
    try:
        with open(path, encoding="utf-8") as handle:
            payload = json.load(handle)
    except (OSError, UnicodeDecodeError) as error:
        raise PayloadError(f"--input file {path_argument!r} can't be read ({error})") from error
    except json.JSONDecodeError as error:
        raise PayloadError(f"--input file {path_argument!r} isn't valid JSON ({error})") from error
    if not isinstance(payload, dict):
        raise PayloadError(f"--input file {path_argument!r} isn't a JSON object")
    return payload


def read_input_payload(command, cwd):
    """Parse a single `gh api ... --input <file>` command and load its JSON body."""
    tokens = _tokenize(command)
    if len(tokens) < 2 or os.path.basename(tokens[0]) != "gh" or tokens[1] != "api":
        raise PayloadError("--input is only scanned for a plain `gh api` command")
    path_argument, other_arguments = _split_input_argument(tokens)
    _reject_field_flags(other_arguments)
    payload = _load(_resolve(path_argument, cwd), path_argument)
    return InputPayload(path_argument, tuple(other_arguments), payload)
