#pragma once
#include <ArduinoBLE.h>
class HCIClass {
public:
    int readLeBufferSize(uint16_t &size, uint8_t &packets);
    int sendAclPkt(uint16_t handle, uint8_t cid, uint8_t len, void *data);
    int disconnect(uint16_t handle);
private:
    friend struct Controller;
    uint8_t _maxPkt = 0, _pendingPkt = 0;
};
extern HCIClass &HCI;
