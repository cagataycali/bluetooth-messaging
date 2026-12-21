# make test    run every core test with the address and undefined-behaviour sanitizers
# make hello   run the example and check that README.md shows it exactly as it is
# make lib     build a shared library for the host
CC ?= cc
OUT ?= build
SRC = src/btm.c src/btm_noise.c src/btm_find.c src/btm_stream.c src/monocypher/monocypher.c src/monocypher/monocypher-ed25519.c
HDR = include/btm.h src/btm_noise.h
WARN = -std=c99 -Wall -Wextra -Wshadow
SAN = -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=all

ALL = noise find stream mesh mesh-small safety safety-small hostile hostile-small attacks attacks-small mixed scale
test: hello $(ALL:%=$(OUT)/%)
	$(OUT)/noise
	$(OUT)/find
	$(OUT)/stream
	$(OUT)/mesh
	$(OUT)/mesh-small
	$(OUT)/safety
	$(OUT)/safety-small
	$(OUT)/hostile
	$(OUT)/hostile-small
	$(OUT)/attacks
	$(OUT)/attacks-small
	$(OUT)/mixed $(OUT)/big.so $(OUT)/small.so 10
	$(OUT)/mixed $(OUT)/big.so $(OUT)/small.so 30
	$(OUT)/scale
# The first C block of the README is examples/hello.c, and the first text block is what it prints.
hello: $(OUT)/hello
	awk '/^```/ {if (on) exit; on = $$0 == "```c"; next} on' README.md | cmp - examples/hello.c
	$(OUT)/hello > $(OUT)/hello.txt
	awk '/^```/ {if (on) exit; on = $$0 == "```text"; next} on' README.md | cmp - $(OUT)/hello.txt
$(OUT)/hello: examples/hello.c $(SRC) $(HDR)
	@mkdir -p $(OUT)
	$(CC) $(WARN) $(SAN) -Iinclude examples/hello.c $(SRC) -o $@ -lm
$(OUT)/noise: tests/test_noise.c $(SRC) $(HDR)
	@mkdir -p $(OUT)
	$(CC) $(WARN) $(SAN) tests/test_noise.c $(SRC) -o $@ -lm
$(OUT)/find: tests/test_find.c $(SRC) $(HDR)
	@mkdir -p $(OUT)
	$(CC) $(WARN) $(SAN) tests/test_find.c $(SRC) -o $@ -lm
$(OUT)/stream: tests/test_stream.c $(SRC) $(HDR)
	@mkdir -p $(OUT)
	$(CC) $(WARN) $(SAN) tests/test_stream.c $(SRC) -o $@ -lm
$(OUT)/mesh: tests/test_mesh.c $(SRC) $(HDR)
	@mkdir -p $(OUT)
	$(CC) $(WARN) $(SAN) tests/test_mesh.c $(SRC) -o $@ -lm
$(OUT)/mesh-small: tests/test_mesh.c $(SRC) $(HDR)
	@mkdir -p $(OUT)
	$(CC) $(WARN) $(SAN) -DBTM_SMALL tests/test_mesh.c $(SRC) -o $@ -lm
$(OUT)/safety: tests/test_safety.c tests/test_mesh.c $(SRC) $(HDR)
	@mkdir -p $(OUT)
	$(CC) $(WARN) $(SAN) -Isrc tests/test_safety.c $(SRC) -o $@ -lm
$(OUT)/safety-small: tests/test_safety.c tests/test_mesh.c $(SRC) $(HDR)
	@mkdir -p $(OUT)
	$(CC) $(WARN) $(SAN) -Isrc -DBTM_SMALL -DBTM_MAX_LINKS=4 tests/test_safety.c $(SRC) -o $@ -lm
$(OUT)/attacks: tests/test_attacks.c tests/test_safety.c tests/test_mesh.c $(SRC) $(HDR)
	@mkdir -p $(OUT)
	$(CC) $(WARN) $(SAN) -Isrc tests/test_attacks.c $(SRC) -o $@ -lm
$(OUT)/attacks-small: tests/test_attacks.c tests/test_safety.c tests/test_mesh.c $(SRC) $(HDR)
	@mkdir -p $(OUT)
	$(CC) $(WARN) $(SAN) -Isrc -DBTM_SMALL -DBTM_MAX_LINKS=4 tests/test_attacks.c $(SRC) -o $@ -lm
# The small and the default build in one process
$(OUT)/mixed: tests/test_mixed.c $(SRC) $(HDR)
	@mkdir -p $(OUT)
	$(CC) -std=c99 -O1 -fPIC -shared -Iinclude $(SRC) -o $(OUT)/big.so -lm
	$(CC) -std=c99 -O1 -fPIC -shared -DBTM_SMALL -Iinclude $(SRC) -o $(OUT)/small.so -lm
	$(CC) -std=gnu99 -Wall -O1 -Iinclude tests/test_mixed.c -o $@ $(if $(filter Linux,$(shell uname)),-ldl)
# These two include btm.c to look inside.
$(OUT)/hostile: tests/test_hostile.c tests/test_mesh.c $(SRC) $(HDR)
	@mkdir -p $(OUT)
	$(CC) $(WARN) $(SAN) tests/test_hostile.c $(filter-out src/btm.c,$(SRC)) -o $@ -lm
$(OUT)/hostile-small: tests/test_hostile.c tests/test_mesh.c $(SRC) $(HDR)
	@mkdir -p $(OUT)
	$(CC) $(WARN) $(SAN) -DBTM_SMALL tests/test_hostile.c $(filter-out src/btm.c,$(SRC)) -o $@ -lm
# Hundreds of nodes: optimised, and without the sanitizers. See tests/scale.c for measurements.
$(OUT)/scale: tests/scale.c $(SRC) $(HDR)
	@mkdir -p $(OUT)
	$(CC) $(WARN) -O2 tests/scale.c $(filter-out src/btm.c,$(SRC)) -o $@ -lm
# The simulation numbers in docs/STATUS.md; takes a few minutes.
measure: $(OUT)/scale
	for t in "crowds 50" "crowds 150" "crowds 300" "geo 300" "grid 300"; do $(OUT)/scale $$t 120; done
lib:
	@mkdir -p $(OUT)
	$(CC) $(WARN) -O2 -fPIC -shared $(SRC) -o $(OUT)/libbtm.so -lm
clean:
	rm -rf $(OUT)
.PHONY: test hello lib clean measure
