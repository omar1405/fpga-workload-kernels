# fpga-workload-kernels: lint, unit tests, RTL regression, figures, PPA report.
# Needs python3 (pytest, matplotlib), iverilog/vvp and verilator. `make synth` also needs yosys.
# On Windows use: make PY=python

PY ?= python3

.PHONY: all test quick unit lint synth figures ppa-report clean
all: lint test

test: unit       ## unit tests, then the full RTL regression (371 cases)
	$(PY) scripts/run_tests.py

quick: unit      ## unit tests, then a short RTL regression (112 cases)
	$(PY) scripts/run_tests.py --quick

unit:            ## pytest: the golden models against textbook references
	$(PY) -m pytest -q

lint:            ## Verilator -Wall on every module over parameter corners
	$(PY) scripts/lint.py

synth:           ## Yosys: every PPA configuration elaborates and maps
	$(PY) scripts/synth_check.py

figures:         ## docs/img/traces.png and cycles.png
	$(PY) scripts/make_figures.py

ppa-report:      ## README table and docs/img/ppa.png from ppa/results/*.csv
	$(PY) scripts/ppa_report.py

clean:
	rm -rf build
