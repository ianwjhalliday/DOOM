// Every Doom header that the Zig code uses, translated once by the build
// into the "c" module (see build.zig), so all Zig files share one set of
// C types.
#include "d_event.h"
#include "doomdef.h"
#include "doomtype.h"
#include "m_fixed.h"
#include "p_local.h"
#include "r_defs.h"

// libc and BSD sockets headers used by i_system.zig and i_net.zig.
#include <arpa/inet.h>
#include <netdb.h>
#include <stdio.h>
#include <sys/time.h>
#include <unistd.h>
