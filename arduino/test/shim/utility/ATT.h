#pragma once
#include <ArduinoBLE.h>
#define ATT_CID 4
class ATTClass {
public:
    uint16_t connectionHandle(uint8_t type, const uint8_t address[6]) const;
    uint16_t mtu(uint16_t handle) const;
    void setMaxMtu(uint16_t m) { max = m; }
    uint16_t max = 23;
};
extern ATTClass &ATT;
