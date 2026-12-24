"""Run an ideal-clock, typical-corner setup estimate on all mapped designs."""
from pathlib import Path
import re
import subprocess

root = Path(__file__).resolve().parent.parent
out = root / "build/synth"
rows = ["OpenSTA " + subprocess.check_output(["sta", "-version"],text=True).strip(),
        "Period 10 ns, IO delay 0, input slew 50 ps, load 5 fF, no parasitics",
        "case                       slack_ns  period_minus_slack_ns"]
for case in sorted(out.glob("*_s[123]_pre[01]_extra*/mapped.v")):
    wd = case.parent
    # Split internal buses to avoid concatenated LHS constructs in older STA.
    subprocess.run(["yosys","-q","-p","read_liberty -lib -ignore_miss_func tech.lib; "
                    "read_verilog mapped.v; hierarchy -check -top fp_dot2; "
                    "splitnets; clean -purge; write_verilog -noattr -simple-lhs sta.v"],
                   cwd=wd, check=True)
    result = subprocess.run(["sta","-no_init","-exit",str(root/"synth/timing.tcl")],
                            stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,
                            cwd=wd,check=True).stdout
    (wd/"timing.log").write_text(result)
    match = re.search(r"([-0-9.]+)\s+slack \(",result)
    if not match or re.search(r"(Error|Warning):",result):
        raise SystemExit(f"Check {wd}/timing.log")
    slack = float(match[1])
    rows.append(f"{wd.name:26} {slack:8.4f} {10-slack:16.4f}")
if len(rows)==3:
    raise SystemExit("No mapped netlists. Run make synth first.")
text = "\n".join(rows)+"\n"
(out/"timing.txt").write_text(text)
print(text,end="")
