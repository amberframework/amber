// A second socket can share an endpoint with a bound but idle descriptor.
// Verify this descriptor before interpreting the listening rows from ss.
#include <stdbool.h>
#include <sys/socket.h>

bool amber_test_is_listening(int fd) {
  int listening = 0;
  socklen_t size = sizeof(listening);
  return getsockopt(fd, SOL_SOCKET, SO_ACCEPTCONN, &listening, &size) == 0 &&
         size == sizeof(listening) && listening != 0;
}
