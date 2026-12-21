# Keep the ordinary regression and UVM binaries free of coverage instrumentation.
COV := obj_dir/rtl_coverage
COV_FLAGS := --binary --timing --assert --coverage-line --coverage-branch \
    --coverage-expr --coverage-toggle --coverage-per-instance --coverage-max-width 4096 \
    -j $(UVM_JOBS)
COV_SCOPE := verification/coverage/scope.vlt
COV_BENCH := $(COV)/engine/Vtb_protocol_engine
COV_UVM := $(COV)/uvm/Vtb_uvm_engine
COV_DEPS := $(COV_SCOPE) verification/coverage/coverage.mk

.PHONY: coverage coverage-build coverage-run
coverage:
	bash verification/uvm/run_isolated.sh coverage-run

coverage-build: $(COV_BENCH) $(COV_UVM)

$(COV_BENCH): $(ENGINE_RTL) $(ENGINE_TB) $(COV_DEPS)
	mkdir -p $(@D)
	$(UVM_VERILATOR) $(COV_FLAGS) -Wall --top-module tb_protocol_engine -GDEPTH=4 \
	    --Mdir $(@D) $(COV_SCOPE) $(ENGINE_RTL) $(ENGINE_TB)
	touch "$@"

$(COV_UVM): $(UVM_ENG_SOURCES) $(wildcard verification/uvm/engine_*.svh) $(wildcard $(UVM_SRC)/uvm_pkg.sv) $(COV_DEPS) | check-uvm
	mkdir -p $(@D)
	$(UVM_VERILATOR) $(COV_FLAGS) --timescale 1ns/1ps -Wno-fatal --top-module tb_uvm_engine \
	    --Mdir $(@D) "+incdir+$(UVM_SRC)" +incdir+verification/uvm +define+UVM_NO_DPI \
	    $(COV_SCOPE) "$(UVM_SRC)/uvm_pkg.sv" $(UVM_ENG_SOURCES)
	touch "$@"

coverage-run: coverage-build
	$(PYTHON) -m verification.coverage.run
