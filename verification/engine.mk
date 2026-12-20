# Integration tests use the host port and the synthesizable instruction RAM.
ENGINE_RTL := rtl/word_fifo.sv rtl/protocol_cpu.sv rtl/protocol_engine.sv
ENGINE_TB := verification/tb_protocol_engine.sv
DEPTH ?= 4
ENGINE_DIR := obj_dir/engine_$(DEPTH)
ENGINE_SIM := $(ENGINE_DIR)/Vtb_protocol_engine
ENGINE_FLAGS := --timing --assert -Wall --top-module tb_protocol_engine -GDEPTH=$(DEPTH)
ENGINE_RUN := $(PYTHON) -m verification.test_engine --depth $(DEPTH) --seed $(SEED)
YOSYS ?= yosys
DEMO ?= spi

.PHONY: engine-lint engine-build engine engine-wave engine-matrix engine-synth full-check
engine-lint:
	$(VERILATOR) --lint-only -Wall --top-module protocol_engine $(ENGINE_RTL)
	$(VERILATOR) --lint-only $(ENGINE_FLAGS) $(ENGINE_RTL) $(ENGINE_TB)

engine-build: $(ENGINE_SIM)
$(ENGINE_SIM): $(ENGINE_RTL) $(ENGINE_TB) verification/engine.mk
	mkdir -p $(ENGINE_DIR)
	$(VERILATOR) --binary --trace $(ENGINE_FLAGS) --Mdir $(ENGINE_DIR) $(ENGINE_RTL) $(ENGINE_TB)
	touch "$@"

engine: $(ENGINE_SIM)
	$(ENGINE_RUN)

engine-wave: $(ENGINE_SIM)
	$(ENGINE_RUN) --case $(DEMO) --wave

engine-matrix:
	$(MAKE) -f verification/rtl.mk engine DEPTH=1
	$(MAKE) -f verification/rtl.mk engine DEPTH=3
	$(MAKE) -f verification/rtl.mk engine DEPTH=4

engine-synth:
	mkdir -p obj_dir
	$(YOSYS) -l obj_dir/engine-synth.log -s verification/engine.ys

full-check: check engine-lint engine

.PHONY: engine-xc7
engine-xc7:
	mkdir -p obj_dir
	$(YOSYS) -l obj_dir/engine-xc7.log -s verification/engine_xc7.ys
	@grep -q 'Estimated number of LCs' obj_dir/engine-xc7.log
