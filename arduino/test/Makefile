# make test    run the library on this computer, with simulated phones around it, once for each kind of board:
#              small = two connections, large = four (Nano 33 BLE, Nicla Vision), single = one (Nicla Sense ME, Nicla Voice)
OUT ?= build
BIG = ../../core/src
CORE = ../src/core/src
PARTS = $(notdir $(wildcard $(BIG)/btm*.c)) monocypher/monocypher.c monocypher/monocypher-ed25519.c
WARN = -Wall -Wextra
SAN = -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=all
BOARD = -DARDUINO=10800 -DBTM_HOST_TEST -Ishim
CPP = ../src/BluetoothMessaging.cpp ../src/btm_radio_arduinoble.cpp shim/shim.cpp test.cpp
ALL = $(wildcard ../src/* ../src/core/*/* $(BIG)/* ../../core/include/* shim/* shim/*/* *.c *.h *.cpp)

test: $(OUT)/small $(OUT)/large $(OUT)/single
	$(OUT)/small
	$(OUT)/large
	$(OUT)/single
$(OUT)/large: KIND = -DBTM_HOST_LARGE_BOARD
$(OUT)/single: KIND = -DARDUINO_NICLA
$(OUT)/small $(OUT)/large $(OUT)/single: $(ALL) $(OUT)/libphone.so
	@mkdir -p $@-parts
	cd $@-parts && $(CC) -std=c99 $(WARN) $(SAN) $(BOARD) $(KIND) -I$(CURDIR)/shim -c $(addprefix $(CURDIR)/$(CORE)/,$(PARTS))
	$(CXX) -std=c++14 $(WARN) -Wno-unused-private-field $(SAN) $(BOARD) $(KIND) $(CPP) $@-parts/*.o $(OUT)/libphone.so -lm -o $@
$(OUT)/libphone.so: $(ALL)
	@mkdir -p $(OUT)
	$(CC) -std=c99 $(WARN) $(SAN) -fPIC -shared -fvisibility=hidden phone.c $(addprefix $(BIG)/,$(PARTS)) -lm -o $@
clean:
	rm -rf $(OUT)
.PHONY: test clean
