#!/usr/bin/env python3
"""Compare FP dot-product pipelines using Yosys and Nangate45 typical.

python3 synth/area.py --fetch              # download once under build/synth/
python3 synth/area.py --lib FILE           # use the same library offline
python3 synth/area.py --fa --stages 1 2 3  # use cached library, map full adders

The area is a sum of standard cell areas, excluding routing and clock tree.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
from urllib.request import urlopen


ROOT = Path(__file__).resolve().parent.parent
LIB_URL = ("https://raw.githubusercontent.com/The-OpenROAD-Project/"
           "OpenROAD-flow-scripts/6c6fc7e21b2d0b5b88b1a52d0a5860ea4d88e9e5/"
           "flow/platforms/nangate45/lib/NangateOpenCellLibrary_typical.lib")
LIB_SHA256 = "8d540a4d4cf6d09d27c87ad067857a9c0c2eeb023ab7a56e058cd3113db4e9b1"

# Prove the map for all eight input triples using the Liberty logic functions.
# Reset the design before loading the actual RTL.
FA_CHECK = """read_liberty -ignore_miss_func tech.lib
read_verilog -DCHECK_FA fa_map.v
prep -top dot2_check_fa -flatten
sat -verify -prove mismatch 0
design -reset
"""

FA_MAP = """extract_fa -fa
clean
techmap -map fa_map.v
select -assert-none t:$fa
select -assert-any t:FA_X1
"""


def get_lib(args):
    lib = args.lib or args.out / "NangateOpenCellLibrary_typical.lib"
    if lib.exists():
        data = lib.read_bytes()
    elif args.fetch:
        print("Downloading", LIB_URL)
        with urlopen(LIB_URL, timeout=60) as stream:
            data = stream.read()
    else:
        raise SystemExit(f"Missing {lib}. Use --fetch to download or --lib FILE.")
    if hashlib.sha256(data).hexdigest() != LIB_SHA256:
        raise SystemExit(f"Unexpected Nangate45 library SHA-256 for {lib}")
    if not lib.exists():
        lib.write_bytes(data)
    return lib.resolve()


def run(args, lib, stages, pre, bits):
    work = args.out / f"{args.mode}_s{stages}_pre{pre}_extra{bits}"
    work.mkdir(parents=True, exist_ok=True)
    # Relative names also allow the project directory to contain spaces.
    sources = {"tech.lib": lib, "rtl.v": args.rtl.resolve()}
    if args.fa:
        sources["fa_map.v"] = ROOT / "synth/fa_map.v"
    for filename, target in sources.items():
        link = work / filename
        if link.is_symlink():
            link.unlink()
        link.symlink_to(target)
    script = f"""{FA_CHECK if args.fa else ''}read_verilog rtl.v
chparam -set STAGES {stages} -set PRENORM {pre} -set EXTRA_BITS {bits} {args.top}
hierarchy -check -top {args.top}
synth -flatten -top {args.top} -noabc
# Discard flatten metadata, which would otherwise count as unmapped cells.
delete t:$scopeinfo
check -assert
tee -o generic.json stat -json
{FA_MAP if args.fa else ''}dfflibmap -liberty tech.lib
abc -liberty tech.lib
clean
read_liberty -lib -ignore_miss_func tech.lib
check -mapped -assert
stat -liberty tech.lib
tee -o mapped.json stat -liberty tech.lib -json
clean -purge
setundef -zero
write_verilog -noattr -simple-lhs mapped.v
"""
    (work / "run.ys").write_text(script)
    with (work / "run.log").open("w") as log:
        proc = subprocess.run(["yosys", "-s", "run.ys"], cwd=work,
                              stdout=log, stderr=subprocess.STDOUT)
    if proc.returncode:
        raise SystemExit(f"Yosys failed. See {work}/run.log")
    generic = json.loads((work / "generic.json").read_text())["design"]
    mapped = json.loads((work / "mapped.json").read_text())["design"]
    cells = mapped["num_cells_by_type"]
    # This design uses positive-edge DFFs only. Check before using their
    # area (4.522 um^2 in the pinned library) to split the total.
    if any(("DFF" in cell and cell != "DFF_X1") or cell.startswith("$")
           for cell in cells):
        raise SystemExit(f"Unexpected cell type. Inspect {work}/mapped.json")
    dffs = cells["DFF_X1"]
    fas = cells.get("FA_X1", 0)
    if args.fa and not fas:
        raise SystemExit(f"No full adders in {work}/mapped.json")
    n_cells = mapped["num_cells"]
    total = mapped["area"]
    seq = dffs * 4.522
    return (args.mode, stages, pre, bits, generic["num_cells"], n_cells,
            n_cells - dffs, dffs, fas, total - seq, seq, total)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--fetch", action="store_true", help="fetch missing liberty")
    group.add_argument("--lib", type=Path, help="local Nangate45 typical .lib")
    parser.add_argument("--rtl", type=Path, default=ROOT / "rtl/fp_dot2.v")
    parser.add_argument("--top", default="fp_dot2")
    parser.add_argument("--fa", action="store_true", help="extract and map full adders to FA_X1")
    parser.add_argument("--stages", nargs="+", type=int, choices=[1, 2, 3], default=[3])
    parser.add_argument("--prenorm", nargs="+", type=int, choices=[0, 1], default=[0, 1])
    parser.add_argument("--bits", nargs="+", type=int, choices=range(21), default=[0])
    parser.add_argument("--out", type=Path, default=ROOT / "build/synth")
    args = parser.parse_args()
    if not re.fullmatch(r"[a-zA-Z_][a-zA-Z0-9_]*", args.top):
        parser.error("expected a Verilog identifier")
    args.mode = "fa" if args.fa else "abc"
    args.out.mkdir(parents=True, exist_ok=True)
    lib = get_lib(args)
    rows = [run(args, lib, s, p, b) for s in args.stages
            for p in args.prenorm for b in args.bits]
    result = [
        subprocess.check_output(["yosys", "-V"], text=True).strip(),
        f"RTL {args.rtl.name} SHA256 {hashlib.sha256(args.rtl.read_bytes()).hexdigest()}",
        f"Nangate45 typical 1.1V 25C SHA256 {LIB_SHA256}",
        "Generic counts before FA extraction and ABC. FA_X1 included in comb_cells.",
        "Mapped areas in um^2, no timing constraints.",
        "mode STAGES PRENORM EXTRA_BITS generic mapped comb_cells  DFF FA_X1"
        "   comb_area    seq_area   total_area",
    ]
    for row in rows:
        result.append("%4s %6d %7d %10d %7d %6d %10d %4d %5d %11.3f %11.3f %12.3f" % row)
    summary = "\n".join(result) + "\n"
    (args.out / f"summary_{args.mode}.txt").write_text(summary)
    print(summary, end="")


if __name__ == "__main__":
    main()
