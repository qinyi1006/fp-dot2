SHELL := /bin/bash
.SHELLFLAGS := -e -o pipefail -c
.DEFAULT_GOAL := quick

STAGES ?= 1
PRENORM ?= 0
EXTRA ?= 0
SEED ?= 2026
RANDOM_N ?= 1000000
JOBS ?= 2
LIB ?=
LIB_OPT = $(if $(LIB),--lib "$(LIB)",--fetch)
RTL := rtl/fp_dot2.v
TB := tb/tb_fp_dot2.sv
TOP := tb_fp_dot2
CFG := s$(STAGES)_pre$(PRENORM)_extra$(EXTRA)
IVFLAGS := -g2012 -s $(TOP) -P$(TOP).LATENCY=$(STAGES) -P$(TOP).PRENORM=$(PRENORM) -P$(TOP).EXTRA_BITS=$(EXTRA)
VFLAGS := --binary --top-module $(TOP) -j $(JOBS) -GLATENCY=$(STAGES) -GPRENORM=$(PRENORM) -GEXTRA_BITS=$(EXTRA)
VDIR := build/verilator_$(CFG)
FULL := build/full_$(SEED)_$(RANDOM_N).vec
QUICK := build/quick_$(SEED).vec
TEST_ARGS = +VECTORS=$(FULL) +EXPECT=$$(wc -l < $(FULL)) +FULL_COVERAGE

.PHONY: quick full bubbles regress lint synth sta gate
build:
	mkdir -p build
$(QUICK): tb/vectors.py | build
	python3 $< --seed $(SEED) --random 20000 --output $@ | tee $@.log
$(FULL): tb/vectors.py | build
	python3 $< --seed $(SEED) --full --random $(RANDOM_N) --output $@ | tee $@.log
quick: $(QUICK)
	iverilog $(IVFLAGS) -Wall -o build/iv_$(CFG) $(RTL) $(TB)
	vvp build/iv_$(CFG) +VECTORS=$< +EXPECT=$$(wc -l < $<) | tee build/quick_$(CFG).log
$(VDIR)/V$(TOP): $(RTL) $(TB) | build
	verilator $(VFLAGS) --Mdir $(VDIR) $(RTL) $(TB) > $(VDIR).log
full: $(VDIR)/V$(TOP) $(FULL)
	$< $(TEST_ARGS) +CONTINUOUS | tee build/full_$(CFG).log
bubbles: $(VDIR)/V$(TOP) $(FULL)
	$< $(TEST_ARGS) | tee build/bubbles_$(CFG).log
regress: $(FULL)
	for s in 1 2 3; do for p in 0 1; do $(MAKE) full STAGES=$$s PRENORM=$$p; done; done
	$(MAKE) bubbles STAGES=3 PRENORM=0
lint: | build
	iverilog -g2001 -Wall -s fp_dot2 -t null $(RTL)
	for s in 1 2 3; do for p in 0 1; do verilator --lint-only -Wall -Wno-DECLFILENAME -GSTAGES=$$s -GPRENORM=$$p $(RTL); done; done
synth:
	python3 synth/area.py $(LIB_OPT) --stages 1 2 3
	python3 synth/area.py $(LIB_OPT) --stages 1 2 3 --fa
sta:
	python3 synth/timing.py
MAP ?= abc
NET := build/synth/$(MAP)_$(CFG)
build/gate_$(SEED).vec: $(QUICK) Makefile
	awk 'NR<=30 || NR%17==0' $< > $@
gate: build/gate_$(SEED).vec
	cd $(NET) && yosys -q -p 'read_liberty -ignore_miss_func tech.lib; write_verilog -noattr cells.v'
	iverilog $(IVFLAGS) -DGATE_LEVEL -o build/gate_$(MAP)_$(CFG) $(NET)/cells.v $(NET)/mapped.v $(TB)
	vvp build/gate_$(MAP)_$(CFG) +VECTORS=$< +EXPECT=$$(wc -l < $<) | tee build/gate_$(MAP)_$(CFG).log
.DELETE_ON_ERROR:

.PHONY: prove
prove: | build
	for cfg in '38 9 38' '64 10 25' '28 10 28' '54 10 25'; do \
	  read w d o <<< "$$cfg"; echo "W=$$w D=$$d O=$$o"; \
	  yosys -Q -p "read_verilog -sv $(RTL) tb/jam_proof.sv; chparam -set W $$w -set D $$d -set O $$o jam_proof; prep -top jam_proof -flatten; sat -verify -prove mismatch 0 -show-inputs" > build/prove_$$w.log; \
	  grep 'SAT proof finished' build/prove_$$w.log; \
	done

.PHONY: oracle
oracle: $(FULL)
	verilator --binary -j $(JOBS) --Mdir build/check --top-module check_vectors tb/sv_oracle.sv > build/oracle_compile.log
	build/check/Vcheck_vectors +VECTORS=$< +EXPECT=$$(wc -l < $<) | tee build/oracle.log

.PHONY: checker-test
checker-test: | build
	iverilog $(IVFLAGS) -o build/negative $(RTL) $(TB)
	sed '1s/27800000/27800001/' tb/known.vec > build/corrupt.vec
	if vvp build/negative +VECTORS=build/corrupt.vec +EXPECT=30 > build/negative.log 2>&1; then exit 1; fi
	grep 'line 1 .*expected=27800001 got=27800000' build/negative.log
	@echo "PASS intentional one-bit error detected"
