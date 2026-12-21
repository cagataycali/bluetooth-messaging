/* Just enough of Arduino to run the library on a computer. Time is simulated: the test moves it. */
#pragma once
#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
extern uint32_t sim_time;
inline uint32_t millis() { return sim_time; } /* unsigned long on a board, where that has 32 bits */
inline void delay(uint32_t ms) { sim_time += ms; }
