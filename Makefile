FPC ?= fpc
DATA2INC ?= data2inc

BUILD_DIR := build
UNIT_DIR := $(BUILD_DIR)/units
DEBUG_UNIT_DIR := $(BUILD_DIR)/units-debug
TEST_UNIT_DIR := $(BUILD_DIR)/units-test
INC_DIR := $(BUILD_DIR)/inc

SRC_DIRS := -Fusrc -Fusrc/core -Fusrc/db -Fusrc/sync -Fusrc/output \
            -Fusrc/cli -Fusrc/thumb -Fi$(INC_DIR)

COMMON_FLAGS := -Mobjfpc -Sh -Fcutf8 -vewnhibq $(SRC_DIRS)
# -O3 -Os: FPC's -Os alone drops to -O0-level codegen, so always pair it with -O3.
# -k-z -knoseparate-code: drop ld.bfd's extra 4 KiB-padded LOAD segment.
SIZE_FLAGS := -O3 -Os -CX -XXs -k-z -knoseparate-code
RELEASE_FLAGS := $(COMMON_FLAGS) $(SIZE_FLAGS) -FE. -FU$(UNIT_DIR)
DEBUG_FLAGS := $(COMMON_FLAGS) -g -gl -gh -Criot -Sa -FE. -FU$(DEBUG_UNIT_DIR)
TEST_FLAGS := $(COMMON_FLAGS) -g -gl -gh -Criot -Sa -Futests -FE$(BUILD_DIR) -FU$(TEST_UNIT_DIR)

ASSETS_INC := $(INC_DIR)/report_css.inc $(INC_DIR)/report_js.inc

.PHONY: all release debug listremo listremo-thumb thumb assets test parity-test clean

all: release

release: listremo listremo-thumb

assets: $(ASSETS_INC)

$(INC_DIR)/report_css.inc: assets/report.css
	@mkdir -p $(INC_DIR)
	$(DATA2INC) -B -A $< $@ ReportCssBytes

$(INC_DIR)/report_js.inc: assets/report.js
	@mkdir -p $(INC_DIR)
	$(DATA2INC) -B -A $< $@ ReportJsBytes

listremo: $(ASSETS_INC)
	@mkdir -p $(UNIT_DIR)
	$(FPC) $(RELEASE_FLAGS) -o$@ src/listremo.pas

listremo-thumb: $(ASSETS_INC)
	@mkdir -p $(UNIT_DIR)
	$(FPC) $(RELEASE_FLAGS) -o$@ src/listremo_thumb.pas

thumb: listremo-thumb

debug: $(ASSETS_INC)
	@mkdir -p $(DEBUG_UNIT_DIR)
	$(FPC) $(DEBUG_FLAGS) -olistremo src/listremo.pas
	$(FPC) $(DEBUG_FLAGS) -olistremo-thumb src/listremo_thumb.pas

test: $(ASSETS_INC)
	@mkdir -p $(TEST_UNIT_DIR)
	$(FPC) $(TEST_FLAGS) -otest_runner tests/test_runner.pas
	./$(BUILD_DIR)/test_runner --all --format=plain

parity-test: release
	bash tests/parity_test.sh

clean:
	rm -rf $(BUILD_DIR) listremo listremo-thumb
