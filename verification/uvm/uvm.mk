# Optional UVM ADD and ALU test. Keep this separate from the 5.032 regression.
UVM_VERILATOR ?= verilator
UVM_JOBS ?= 3
UVM_BUILD := obj_dir/uvm_add
UVM_TOP := tb_uvm_add
UVM_SIM := $(UVM_BUILD)/V$(UVM_TOP)
UVM_TB := verification/uvm/$(UVM_TOP).sv

.PHONY: uvm-add uvm-alu check-uvm
check-uvm:
	@test -f "$(UVM_SRC)/uvm_pkg.sv" -a -f "$(UVM_SRC)/uvm_macros.svh" || { echo "Set UVM_SRC to the directory containing uvm_pkg.sv and uvm_macros.svh. See verification/QUICKSTART.md."; exit 2; }

$(UVM_SIM): $(UVM_TB) rtl/protocol_cpu.sv verification/uvm/uvm.mk $(wildcard $(UVM_SRC)/uvm_pkg.sv) | check-uvm
	mkdir -p $(UVM_BUILD)
	$(UVM_VERILATOR) --binary --timing --assert --timescale 1ns/1ps -j $(UVM_JOBS) \
		--Mdir $(UVM_BUILD) --top-module $(UVM_TOP) -Wno-fatal \
		"+incdir+$(UVM_SRC)" +define+UVM_NO_DPI "$(UVM_SRC)/uvm_pkg.sv" \
		rtl/protocol_cpu.sv $(UVM_TB)
	touch "$@"

uvm-add: MARKER := UVM_ADD_PASS
uvm-add: REPORT := $(UVM_BUILD)/run.log
uvm-alu: MARKER := UVM_ALU_PASS
uvm-alu: REPORT := $(UVM_BUILD)/alu.log
uvm-alu: OPT := +full_alu
uvm-add uvm-alu: $(UVM_SIM)
	@$(UVM_SIM) $(OPT) +UVM_NO_RELNOTES > $(REPORT) 2>&1 || { cat $(REPORT); exit 1; }
	@cat $(REPORT)
	@grep -q '$(MARKER)' $(REPORT)
	@grep -Eq '^UVM_ERROR +: +0[[:space:]]*$$' $(REPORT)
	@grep -Eq '^UVM_FATAL +: +0[[:space:]]*$$' $(REPORT)

include verification/uvm/engine.mk
