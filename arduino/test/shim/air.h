/* What the devices around the board can do: the other end of the simulated radio. */
#pragma once
#include <stddef.h>
#include <stdint.h>
int air_connect(int mtu);   /* returns the number of the connection, or -1 if the board is not visible */
void air_disconnect(int c); /* out of range, without a goodbye: what the controller still had to send is lost */
bool air_connected(int c);
int air_payload(int c);     /* longest write or notification on this connection */
bool air_visible();
const char *air_name();
void air_write(int c, const uint8_t *frame, size_t len);
int air_read(int c, uint8_t *frame); /* the next notification, or 0 */
void air_event();           /* a connection event on every link: the controller may deliver what it holds */
void air_stall(int c, bool on); /* the device stays connected but takes nothing */
void air_unseen(bool on);   /* lose the controller's reports of sent packets, as a full receive buffer does */
