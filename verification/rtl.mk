# Run from the project root. Only RTL or testbench changes require recompiling.
.DEFAULT_GOAL := regression
VERILATOR ?= verilator
PYTHON ?= python3
TOP := tb_core_regression
BUILD := obj_dir/core_regression
SIM := $(BUILD)/V$(TOP)
SOURCES := rtl/protocol_cpu.sv verification/$(TOP).sv
FLAGS := --timing --assert -Wall -Wno-UNUSEDSIGNAL --top-module $(TOP)
RUN := $(PYTHON) -m verification.run_regression
CASE ?= add
SEED ?= 314159
TESTS := basic add zero alias halt wrap sub sub_zero logic inc_dec shifts compare \
         loop gpio waits waitpin square spi_mode0 uart_send uart_recv i2c_ack i2c_nack i2c_stretch
GROUPS := baseline alu control protocols

.PHONY: lint build regression $(TESTS) $(GROUPS) wave program random check

lint:
	$(VERILATOR) --lint-only $(FLAGS) $(SOURCES)

build: $(SIM)

$(SIM): $(SOURCES) verification/rtl.mk
	mkdir -p $(BUILD)
	$(VERILATOR) --binary --trace $(FLAGS) --Mdir $(BUILD) $(SOURCES)
	touch "$@"

regression: $(SIM)
	$(RUN)

.PHONY: architecture
architecture:
	$(PYTHON) -m unittest -v verification.test_architecture

check: lint architecture regression random python-tests smoke

.PHONY: python-tests smoke
python-tests:
	@output=$$($(PYTHON) -c 'import test_assembler, test_cpu') && test -z "$$output"
	$(PYTHON) test_assembler.py
	$(PYTHON) test_cpu.py

smoke: obj_dir/smoke/Vtb_protocol_cpu
	cd obj_dir/smoke && ./Vtb_protocol_cpu

obj_dir/smoke/Vtb_protocol_cpu: rtl/protocol_cpu.sv verification/tb_protocol_cpu.sv verification/rtl.mk
	mkdir -p $(@D)
	$(VERILATOR) --binary --timing --trace --assert -Wall --top-module tb_protocol_cpu --Mdir $(@D) $(filter %.sv,$^)
	touch "$@"

random: $(SIM)
	$(PYTHON) -m verification.random_alu --seed $(SEED)

$(GROUPS): $(SIM)
	$(RUN) --suite $@

$(TESTS): $(SIM)
	$(RUN) --case $@

wave: $(SIM)
	$(RUN) --case $(CASE) --wave

program: $(SIM)
	@test -n "$(FILE)" || { echo "Use make program FILE=path/to/program.asm"; exit 2; }
	$(RUN) --program "$(FILE)" --wave

include verification/uvm/uvm.mk

.PHONY: faults
faults: regression
	$(PYTHON) -m verification.fault_checks

include verification/engine.mk

# Separate from full-check. The first formal run installs isolated tools.
.PHONY: formal formal-prove formal-cover formal-faults
formal:
	bash verification/formal/run.sh all

formal-prove formal-cover formal-faults:
	bash verification/formal/run.sh $(@:formal-%=%)

include verification/coverage/coverage.mk
