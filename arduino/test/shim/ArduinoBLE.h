/* A stand-in for the parts of ArduinoBLE 1.4.1 and 2.1.0 that the library uses, with the same names and the same habits:
 * one subscription state for all devices, a count of packets in the controller that survives a lost connection, and a
 * call that waits forever when that count is full (here it stops the test). */
#pragma once
#include <Arduino.h>

enum { BLEWriteWithoutResponse = 0x04, BLEWrite = 0x08, BLENotify = 0x10 };
enum BLEDeviceEvent { BLEConnected, BLEDisconnected };
enum BLECharacteristicEvent { BLESubscribed, BLEUnsubscribed, BLEWritten = 3 };

class BLEDevice {
public:
    BLEDevice(uint8_t type, const uint8_t *address) : _addressType(type) { memcpy(_address, address, 6); }
private:
    uint8_t _addressType;
    uint8_t _address[6];
};
class BLECharacteristic;
typedef void (*BLEDeviceEventHandler)(BLEDevice);
typedef void (*BLECharacteristicEventHandler)(BLEDevice, BLECharacteristic);

class BLELocalCharacteristic {
public:
    BLELocalCharacteristic(const char *uuid, int size) : uuid(uuid), size(size) {}
    const char *uuid;
    int size, length = 0;
    uint8_t value[512];
    BLECharacteristicEventHandler written = nullptr;
    uint16_t handle = 0;
protected:
    uint16_t valueHandle() const { return handle; }
};
class BLECharacteristic {
public:
    BLECharacteristic(const char *uuid, uint16_t, int size) : _local(new BLELocalCharacteristic(uuid, size)) {}
    BLECharacteristic(BLELocalCharacteristic *local) : _local(local) {}
    void setEventHandler(int event, BLECharacteristicEventHandler f) { if (event == BLEWritten) _local->written = f; }
    const uint8_t *value() const { return _local->value; }
    int valueLength() const { return _local->length; }
protected:
    friend class BLEService;
    BLELocalCharacteristic *local() { return _local; }
private:
    BLELocalCharacteristic *_local;
};
class BLEService {
public:
    BLEService(const char *uuid) : uuid(uuid) {}
    void addCharacteristic(BLECharacteristic &c) { if (count < 4) chars[count++] = c.local(); }
    const char *uuid;
    BLELocalCharacteristic *chars[4];
    int count = 0;
};
class BLELocalDevice {
public:
    int begin() { return 1; }
    void poll(unsigned long timeout = 0);
    void setPairable(uint8_t) {}
    void addService(BLEService &s);
    void setEventHandler(BLEDeviceEvent e, BLEDeviceEventHandler f) { handlers[e] = f; }
    void setDeviceName(const char *) {}
    bool setAdvertisedService(const BLEService &) { return true; }
    bool setLocalName(const char *n) { name = n; return true; }
    int advertise();
    const char *name = "";
    BLEDeviceEventHandler handlers[2] = {};
};
extern BLELocalDevice BLE;
