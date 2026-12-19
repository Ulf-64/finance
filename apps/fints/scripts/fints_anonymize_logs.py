#!/usr/bin/env python3
"""Length-preserving anonymizer for AqHBCI log messages.

The log files stay on the analysis machine; only the anonymized fixture
files are copied into the repository.

Anonymize one message of an AqHBCI log (blocks are numbered from 1 in the
order they appear in the log):

    python3 scripts/fints_anonymize_logs.py <log-file> <block-number> <output-file>

Regenerate the bundled fixtures from the original logs (the log directory
must contain the files listed in `FIXTURES`):

    python3 scripts/fints_anonymize_logs.py <log-directory> <output-directory>

Every replacement keeps the byte length, so `HNHBK.message_size` and all
`@<length>@` binary fields remain valid. Always read the result before
committing it: the script cannot recognise every kind of personal data.
"""

import os
import re
import sys

SEPARATORS = b"+:'"


def tokenize(data):
    tokens = []
    i = 0
    n = len(data)
    while i < n:
        c = data[i]
        if c in SEPARATORS:
            tokens.append(("sep", bytes([c])))
            i += 1
        elif c == ord("?"):
            if i + 1 >= n:
                raise ValueError("dangling escape")
            tokens.append(("text", data[i : i + 2]))
            i += 2
        elif c == ord("@"):
            j = data.index(b"@", i + 1)
            length = int(data[i + 1 : j])
            payload = data[j + 1 : j + 1 + length]
            if len(payload) != length:
                raise ValueError("truncated binary")
            tokens.append(("bin", payload))
            i = j + 1 + length
        else:
            j = i
            while j < n and data[j] not in b"+:'?@":
                j += 1
            tokens.append(("text", data[i:j]))
            i = j
    return tokens


def split_tokens(tokens, separator):
    parts = [[]]
    for token in tokens:
        if token == ("sep", separator):
            parts.append([])
        else:
            parts[-1].append(token)
    return parts


def parse_message(data):
    parts = split_tokens(tokenize(data), b"'")
    if parts and not parts[-1]:
        parts = parts[:-1]

    segments = []
    for part in parts:
        if not part:
            segments.append([])
            continue

        elements = []
        for element_tokens in split_tokens(part, b"+"):
            scalars = []
            for scalar_tokens in split_tokens(element_tokens, b":"):
                if not scalar_tokens:
                    scalars.append(None)
                elif len(scalar_tokens) == 1:
                    scalars.append(scalar_tokens[0])
                elif all(token[0] == "text" for token in scalar_tokens):
                    scalars.append(("text", b"".join(token[1] for token in scalar_tokens)))
                else:
                    raise ValueError("adjacent values without separator")
            elements.append(scalars)
        segments.append(elements)

    return segments


def encode_scalar(scalar):
    if scalar is None:
        return b""
    kind, data = scalar
    if kind == "bin":
        return b"@" + str(len(data)).encode() + b"@" + data
    return data


def encode_message(segments):
    out = []
    for segment in segments:
        elements = [b":".join(encode_scalar(s) for s in element) for element in segment]
        out.append(b"+".join(elements) + b"'")
    return b"".join(out)


def is_alnum(byte):
    return 48 <= byte <= 57 or 65 <= byte <= 90 or 97 <= byte <= 122 or 0xC0 <= byte <= 0xFF


def redact_text_bytes(data):
    out = bytearray()
    i = 0
    while i < len(data):
        byte = data[i]
        if byte == ord("?"):
            out.extend(data[i : i + 2])
            i += 2
        elif 48 <= byte <= 57:
            out.append(ord("9"))
            i += 1
        elif is_alnum(byte):
            out.append(ord("X"))
            i += 1
        else:
            out.append(byte)
            i += 1
    return bytes(out)


def redact_xml(data):
    text = data.decode("latin-1")
    parts = re.split(r"(<[^>]*>)", text)

    def redact_node(node):
        # Keep entities intact so the XML stays well formed.
        def replace(match):
            if match.group(1):
                return match.group(1)
            ch = match.group(2)
            if ch.isdigit():
                return "9"
            if ch.isalpha() or ord(ch) > 126 or (ord(ch) < 32 and ch not in "\t\n\r"):
                return "X"
            return ch

        return re.sub(r"(&[^;]+;)|([^\s])", replace, node)

    for index in range(0, len(parts), 2):
        parts[index] = redact_node(parts[index])

    return "".join(parts).encode("latin-1")


def redact_scalar(scalar, mode="text"):
    if scalar is None:
        return None
    kind, data = scalar
    if kind == "text":
        return ("text", redact_text_bytes(data))
    if mode == "xml":
        return ("bin", redact_xml(data))
    if mode == "zero":
        return ("bin", b"\x00" * len(data))
    return scalar


def set_scalar(segment, element_index, scalar_index, mode="text"):
    if element_index >= len(segment):
        return
    element = segment[element_index]
    if scalar_index >= len(element):
        return
    element[scalar_index] = redact_scalar(element[scalar_index], mode)


def set_scalar_unless(segment, element_index, scalar_index, keep):
    if element_index >= len(segment):
        return
    element = segment[element_index]
    if scalar_index >= len(element):
        return
    scalar = element[scalar_index]
    if scalar and scalar[0] == "text" and scalar[1] in keep:
        return
    element[scalar_index] = redact_scalar(scalar)


def zero_binary(segment, element_index):
    set_scalar(segment, element_index, 0, "zero")


def header_type(segment):
    if not segment or not segment[0]:
        return None
    scalar = segment[0][0]
    if scalar and scalar[0] == "text":
        return scalar[1].decode("latin-1")
    return None


def redact_group(segment, element_index, indexes):
    for index in indexes:
        set_scalar(segment, element_index, index)


def redact_hnvsd(segment):
    if len(segment) < 2 or not segment[1]:
        return
    scalar = segment[1][0]
    if not scalar or scalar[0] != "bin":
        return
    data = scalar[1]
    inner = parse_message(data)
    redact_segments(inner)
    anonymized = encode_message(inner)
    if len(anonymized) != len(data):
        raise ValueError("inner message changed length")
    segment[1][0] = ("bin", anonymized)


def redact_segment(typ, segment):
    if typ == "HNHBK":
        # dialog id and the dialog id of the reference message
        set_scalar_unless(segment, 3, 0, {b"0"})
        set_scalar_unless(segment, 5, 0, {b"0"})

    elif typ == "HNVSK":
        # security identification details: cid and identifier
        set_scalar(segment, 4, 1)
        set_scalar_unless(segment, 4, 2, {b"0"})
        # key name: user id
        set_scalar(segment, 7, 2)

    elif typ == "HNSHK":
        set_scalar(segment, 6, 1)
        set_scalar_unless(segment, 6, 2, {b"0"})
        set_scalar(segment, 11, 2)

    elif typ == "HKIDN":
        set_scalar_unless(segment, 2, 0, {b"9999999999"})
        set_scalar_unless(segment, 3, 0, {b"0"})

    elif typ == "HKVVB":
        # registered FinTS product ID: personal to its owner, never publish it
        set_scalar(segment, 4, 0)

    elif typ == "HISYN":
        set_scalar(segment, 1, 0)

    elif typ == "HKTAN":
        redact_group(segment, 3, [0, 2, 3])  # account
        redact_group(segment, 8, [0, 2, 3])  # SMS charge account
        set_scalar(segment, 11, 0)  # TAN medium name

    elif typ == "HKEND":
        set_scalar_unless(segment, 1, 0, {b"0"})

    elif typ == "HITAN":
        set_scalar(segment, 4, 0)  # challenge
        zero_binary(segment, 5)  # HHD_UC
        set_scalar(segment, 7, 0)  # TAN medium name

    elif typ == "HIUPA":
        set_scalar(segment, 1, 0)
        set_scalar(segment, 4, 0)
        set_scalar(segment, 5, 0)

    elif typ == "HIUPD":
        redact_group(segment, 1, [0, 1])  # account number, subaccount
        set_scalar(segment, 2, 0)  # IBAN
        set_scalar(segment, 3, 0)  # customer id
        set_scalar(segment, 6, 0)  # owner name 1
        set_scalar(segment, 7, 0)  # owner name 2
        set_scalar(segment, 9, 1)  # limit amount

    elif typ == "HISAL":
        redact_group(segment, 1, [0, 1])  # account number, subaccount
        set_scalar(segment, 4, 1)  # booked balance amount
        set_scalar(segment, 5, 1)  # pending balance amount
        for index in (6, 7, 8):
            set_scalar(segment, index, 0)  # credit line / available / used

    elif typ == "HISPA":
        for index in range(1, len(segment)):
            set_scalar(segment, index, 0)

    elif typ == "HKSAL":
        redact_group(segment, 1, [0, 1])

    elif typ == "HKCAZ":
        redact_group(segment, 1, [0, 2, 3])

    elif typ in ("HKCCS", "HKIPZ"):
        redact_group(segment, 1, [0, 2, 3])
        redact_scalar_mode(segment, 3, "xml")

    elif typ == "HKCCM":
        redact_group(segment, 1, [0, 2, 3])
        set_scalar(segment, 2, 0)  # sum amount
        redact_scalar_mode(segment, 5, "xml")

    elif typ == "HKSPA":
        redact_group(segment, 1, [0, 2, 3])

    elif typ == "HKVPP":
        zero_binary(segment, 2)

    elif typ == "HKVPA":
        zero_binary(segment, 1)

    elif typ == "HIVPP":
        zero_binary(segment, 1)  # vop id
        zero_binary(segment, 3)  # polling id
        redact_scalar_mode(segment, 5, "xml")  # payment status report
        redact_group(segment, 6, [0, 1, 2, 3, 5])  # result group, keep code
        set_scalar(segment, 7, 0)  # manual authorization notice

    elif typ in ("HICAZ", "HIKAZ"):
        for index in range(1, len(segment)):
            redact_scalar_mode(segment, index, "xml")


def redact_scalar_mode(segment, element_index, mode):
    if element_index >= len(segment):
        return
    element = segment[element_index]
    for index in range(len(element)):
        element[index] = redact_scalar(element[index], mode)


def redact_segments(segments):
    for segment in segments:
        typ = header_type(segment)
        if typ is None:
            continue
        if typ == "HNVSD":
            redact_hnvsd(segment)
        redact_segment(typ, segment)
    return segments


def extract_blocks(path):
    text = open(path, encoding="latin-1").read()
    blocks = re.findall(r"(?:^|\n)size: \d+\n\n(.*?)(?=\nmode:|\Z)", text, re.S)
    return [block.strip("\r\n") for block in blocks]


def anonymize(data):
    segments = parse_message(data)
    redact_segments(segments)
    return encode_message(segments)


FIXTURES = {
        "comdirect_anonymous_bpd_request.fints": ("comdirect-20261120-134001-001.log", 2),
        "comdirect_anonymous_bpd_response.fints": ("comdirect-20261120-134001-001.log", 4),
        "comdirect_login_request.fints": ("20261120-134105-001.log", 2),
        "comdirect_login_response.fints": ("20261120-134105-001.log", 3),
        "comdirect_setup_request.fints": ("20261117-125901-002.log", 2),
        "comdirect_setup_response.fints": ("20261117-125901-002.log", 3),
        "comdirect_saldo_request.fints": ("20261117-130304-001.log", 14),
        "comdirect_saldo_response.fints": ("20261117-130304-001.log", 15),
        "comdirect_camz_request.fints": ("20261117-130304-001.log", 6),
        "comdirect_camz_error_response.fints": ("20261117-130304-001.log", 7),
        "comdirect_vop_request.fints": ("20261120-134105-001.log", 6),
        "comdirect_vop_response.fints": ("20261120-134105-001.log", 7),
        "comdirect_vop_confirm_request.fints": ("20261120-134105-001.log", 10),
        "comdirect_vop_confirm_response.fints": ("20261120-134105-001.log", 11),
        "comdirect_transfer_request.fints": ("20261120-102807-001.log", 6),
        "comdirect_transfer_9076_response.fints": ("20261120-102807-001.log", 7),
        "dkb_init_request.fints": ("dkb-20261120-134001-001.log", 2),
    "dkb_9078_response.fints": ("dkb-20261120-134001-001.log", 4),
}


def anonymize_block(log_path, block_number, output_path):
    blocks = extract_blocks(log_path)
    original = blocks[block_number - 1].encode("latin-1")
    anonymized = anonymize(original)
    if len(anonymized) != len(original):
        raise ValueError(f"{output_path}: length changed")
    with open(output_path, "wb") as handle:
        handle.write(anonymized)
    print(f"{output_path}: {len(original)} bytes")


def main():
    if len(sys.argv) == 4:
        anonymize_block(sys.argv[1], int(sys.argv[2]), sys.argv[3])
    elif len(sys.argv) == 3:
        source_dir, output_dir = sys.argv[1], sys.argv[2]
        os.makedirs(output_dir, exist_ok=True)
        for name, (log_name, block_number) in FIXTURES.items():
            anonymize_block(
                os.path.join(source_dir, log_name),
                block_number,
                os.path.join(output_dir, name),
            )
    else:
        print(__doc__.strip(), file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
