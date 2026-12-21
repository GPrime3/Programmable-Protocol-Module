# Included by uvm.mk. Keep this toolchain separate from the ordinary CPU tests.
UVM_ENG_DIR := obj_dir/uvm_engine
UVM_ENG_TOP := tb_uvm_engine
UVM_ENG_SIM := $(UVM_ENG_DIR)/V$(UVM_ENG_TOP)
UVM_ENG_SOURCES := rtl/word_fifo.sv rtl/protocol_cpu.sv rtl/protocol_engine.sv verification/uvm/tb_uvm_engine.sv
UVM_ENG_LOG = $(UVM_ENG_DIR)/seed_$(SEED).log
UVM_ENG_WAVE = $(UVM_ENG_DIR)/recovery_$(SEED).vcd

.PHONY: uvm-engine uvm-engine-matrix uvm-engine-images uvm-engine-faults uvm-engine-wave
$(UVM_ENG_SIM): $(UVM_ENG_SOURCES) $(wildcard verification/uvm/engine_*.svh) verification/uvm/engine.mk $(wildcard $(UVM_SRC)/uvm_pkg.sv) | check-uvm
	mkdir -p $(UVM_ENG_DIR)
	$(UVM_VERILATOR) --binary --timing --assert --timescale 1ns/1ps -j $(UVM_JOBS) \
		--trace --trace-depth 2 +define+ENGINE_WAVES \
		--Mdir $(UVM_ENG_DIR) --top-module $(UVM_ENG_TOP) -Wno-fatal \
		"+incdir+$(UVM_SRC)" +incdir+verification/uvm +define+UVM_NO_DPI \
		"$(UVM_SRC)/uvm_pkg.sv" $(UVM_ENG_SOURCES)
	touch "$@"

uvm-engine-images:
	mkdir -p $(UVM_ENG_DIR)
	$(PYTHON) -m verification.uvm.engine_images

uvm-engine: $(UVM_ENG_SIM) uvm-engine-images
	@command -v z3 >/dev/null || { echo "z3 is required. Use bash verification/uvm/run_isolated.sh uvm-engine"; exit 1; }
	@echo "UVM engine seed $(SEED)"
	@$(UVM_ENG_SIM) +UVM_NO_RELNOTES +verilator+seed+$(SEED) $(UVM_ENG_TRACE) > $(UVM_ENG_LOG) 2>&1 || { cat $(UVM_ENG_LOG); exit 1; }
	@cat $(UVM_ENG_LOG)
	@grep -q 'ENGINE_OBSERVED' $(UVM_ENG_LOG)
	@grep -Fq '[RECOVERY] cancelled=3f recovered=3f' $(UVM_ENG_LOG)
	@grep -Eq '^UVM_WARNING +: +0[[:space:]]*$$' $(UVM_ENG_LOG)
	@grep -Eq '^UVM_ERROR +: +0[[:space:]]*$$' $(UVM_ENG_LOG)
	@grep -Eq '^UVM_FATAL +: +0[[:space:]]*$$' $(UVM_ENG_LOG)
	@! grep -Eq '(^%Warning|[Ff]ailed to (start|find).*solver)' $(UVM_ENG_LOG)
	@echo "UVM_ENGINE_PASS seed=$(SEED)"

uvm-engine-wave: UVM_ENG_TRACE = +wave=$(UVM_ENG_WAVE)
uvm-engine-wave: uvm-engine
	@test -s "$(UVM_ENG_WAVE)"
	@echo "Waveform: $(UVM_ENG_WAVE)"

uvm-engine-matrix:
	@set -e; for seed in 314159 42 271828; do \
		$(MAKE) -f verification/rtl.mk uvm-engine SEED=$$seed; \
	done

uvm-engine-faults: uvm-engine
	$(PYTHON) -m verification.uvm.engine_faults --seed $(SEED)
