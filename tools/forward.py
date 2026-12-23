# SPDX-License-Identifier: GPL-3.0-only
"""Generate CuprumForward.h from NullMoth's pinned x86_64 tahoe_fwd.h."""

import re
import sys


def catalina(header):
    # In 19H15, IOAccelSubmitter2, IOAccelMemory and IOAccelMemoryMap each
    # lack one virtual method. Every later entry moves down by one pointer.
    header = re.sub(r"^.*isOpportunisticWorkload\(\).*\n", "", header, flags=re.M)

    def displacement(match):
        prefix, family, offset = match.groups()
        missing = {"Context": 2536, "Memory": 336, "MemoryMap": 360}
        if int(offset) > missing[family]:
            return prefix + str(int(offset) - 8)
        return match[0]

    header, count = re.subn(
        r"(NV\w*?(Context|Memory|MemoryMap)::.*?jmpq \*)(\d+)",
        displacement,
        header,
    )

    # Catalina exports the resource vtable but not the four-argument
    # pageoff symbol. Call that overload through the adjacent slot.
    def overload(match):
        original = match[0]
        extra = original.replace("bool* a2)", "bool* a2, unsigned long long a3)")
        return original + extra.replace("jmpq *464(", "jmpq *472(")

    header, copies = re.subn(r"^.*pageoff\(.*bool\* a2\).*\n", overload, header, flags=re.M)
    if count != 49 or copies != 2 or header.count("jmpq *") != 65:
        sys.exit("Unexpected NullMoth forwarding layout for macOS 10.15")
    return header.replace("68 forwarded slots", "65 forwarded slots")


source = sys.stdin.read()
if sys.argv[1] == "1015":
    source = catalina(source)
print("// Copyright (c) 2026 NullMoth Systems and contributors")
print("// SPDX-License-Identifier: GPL-3.0-only")
sys.stdout.write(source.replace("NVAccel", "CuprumGPUAccel").replace("NV", "Cuprum"))
