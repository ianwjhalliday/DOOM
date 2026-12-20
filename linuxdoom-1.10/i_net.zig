// NOTE: This file hasn't been tested. The original code hadn't been tested either.
// It has only been translated more or less 1:1 and made to compile.

const builtin = @import("builtin");
const std = @import("std");
const mem = std.mem;

const d_net = @import("d_net.zig");
const i_system = @import("i_system.zig");
const g_game = @import("g_game.zig");
const m_argv = @import("m_argv.zig");

const DoomCom = d_net.DoomCom;
const DoomData = d_net.DoomData;
const I_Error = i_system.I_Error;
const M_CheckParm = m_argv.M_CheckParm;

//
// NETWORKING
//

// IPPORT_USERRESERVED + 0x1d
var DOOMPORT: u16 = 5000 + 0x1d;

var sendsocket: std.c.fd_t = undefined;
var insocket: std.c.fd_t = undefined;

var sendaddress: [d_net.MAXNETNODES]std.c.sockaddr.in = undefined;


//
// UDPsocket
//
fn UDPsocket() std.c.fd_t {
    // allocate a socket
    const s = std.c.socket(std.c.AF.INET, std.c.SOCK.DGRAM, std.c.IPPROTO.UDP);
    if (s < 0) {
        I_Error("can't create socket: {s}", .{ @tagName(std.posix.errno(s)) });
    }
    return s;
}


//
// BindToLocalPort
//
fn BindToLocalPort(s: std.c.fd_t, port: u16) void {
    const address = std.c.sockaddr.in{
        .port = port,
        .addr = 0,
    };

    const rc = std.c.bind(s, @ptrCast(&address), @sizeOf(std.c.sockaddr.in));
    if (rc < 0) {
        I_Error("BindToPort: bind: {s}", .{ @tagName(std.posix.errno(rc)) });
    }
}


//
// PacketSend
//
fn PacketSend() void {
    var sw = DoomData{
        // byte swap
        .checksum = mem.nativeToBig(c_uint, d_net.netbuffer.checksum),
        .player = d_net.netbuffer.player,
        .retransmitfrom = d_net.netbuffer.retransmitfrom,
        .starttic = d_net.netbuffer.starttic,
        .numtics = d_net.netbuffer.numtics,
        .cmds = undefined,
    };

    for (0..d_net.netbuffer.numtics) |i| {
        sw.cmds[i] = d_net.netbuffer.cmds[i];
        sw.cmds[i].angleturn = mem.nativeToBig(c_short, sw.cmds[i].angleturn);
        sw.cmds[i].consistancy = mem.nativeToBig(c_short, sw.cmds[i].consistancy);
    }

    //std.debug.print("sending {}\n", .{gametic});
    const bytes = mem.asBytes(&sw)[0..@intCast(d_net.doomcom.datalength)];
    _ = std.c.sendto(
        sendsocket,
        bytes.ptr,
        bytes.len,
        0,
        @ptrCast(&sendaddress[@intCast(d_net.doomcom.remotenode)]),
        @sizeOf(std.c.sockaddr.in)
    );
    // Send errors are ignored, as they were in the original:
    // I_Error("SendPacket error: {s}", .{ strerror(errno) });
}


//
// PacketGet
//
fn PacketGet() void {
    var fromaddress = std.c.sockaddr.in{.port = 0, .addr = 0};
    var sl: std.c.socklen_t = @sizeOf(std.c.sockaddr.in);
    var sw: DoomData = undefined;

    const rc = std.c.recvfrom(
        insocket,
        &sw,
        @sizeOf(DoomData),
        0,
        @ptrCast(&fromaddress),
        &sl
    );
    if (rc < 0) {
        const err = std.posix.errno(rc);
        if (err != .AGAIN) {
            I_Error("GetPacket: {s}", .{ @tagName(err) });
        }
        d_net.doomcom.remotenode = -1;               // no packet
        return;
    }

    const S = struct { var first = true; };
    if (S.first) {
        const stdout = i_system.stdout();
        stdout.print("len={}:p=[0x{x} 0x{x}] \n", .{
            rc,
            mem.bytesAsValue(c_int, mem.asBytes(&sw)[0..4]).*,
            mem.bytesAsValue(c_int, mem.asBytes(&sw)[4..8]).*,
        }) catch unreachable;
        S.first = false;
    }

    // find remote node number
    for (0..@intCast(d_net.doomcom.numnodes)) |i| {
        if (fromaddress.addr == sendaddress[i].addr) {
            d_net.doomcom.remotenode = @intCast(i);   // good packet from a game player
            break;
        }
    } else {
        // packet is not from one of the players (new game broadcast)
        d_net.doomcom.remotenode = -1;                // no packet
        return;
    }

    d_net.doomcom.datalength = @intCast(rc);

    // byte swap
    d_net.netbuffer.checksum = mem.bigToNative(u32, sw.checksum);
    d_net.netbuffer.player = sw.player;
    d_net.netbuffer.retransmitfrom = sw.retransmitfrom;
    d_net.netbuffer.starttic = sw.starttic;
    d_net.netbuffer.numtics = sw.numtics;

    for (0..d_net.netbuffer.numtics) |i| {
        d_net.netbuffer.cmds[i] = sw.cmds[i];
        d_net.netbuffer.cmds[i].angleturn = mem.bigToNative(i16, sw.cmds[i].angleturn);
        d_net.netbuffer.cmds[i].consistancy = mem.bigToNative(i16, sw.cmds[i].consistancy);
    }
}


//
// I_InitNetwork
//
pub fn I_InitNetwork() void {
    // struct hostent*     hostentry;      // host information entry

    d_net.doomcom = std.heap.c_allocator.create(DoomCom) catch unreachable;
    d_net.doomcom.* = std.mem.zeroes(DoomCom);

    // set up for network
    var i = M_CheckParm("-dup");
    const dup_arg = if (i != 0 and i < m_argv.myargs.len - 1) m_argv.myargs[i + 1][0] - '0' else 1;
    d_net.doomcom.ticdup = std.math.clamp(dup_arg, 1, 9);

    d_net.doomcom.extratics = @intFromBool(M_CheckParm("-extratic") != 0);

    i = M_CheckParm("-port");
    if (i != 0 and i < m_argv.myargs.len - 1) {
        DOOMPORT = std.fmt.parseInt(u16, m_argv.myargs[i + 1], 0) catch {
            I_Error("Couldn't parse value for -port: '{s}'", .{ m_argv.myargs[i + 1] });
        };
        i_system.stdout().print("using alternate port {}\n", .{DOOMPORT}) catch unreachable;
    }

    // parse network game options,
    //  -net <consoleplayer> <host> <host> ...
    i = M_CheckParm("-net");
    if (i == 0) {
        // single player game
        g_game.netgame = false;
        d_net.doomcom.id = d_net.DOOMCOM_ID;
        d_net.doomcom.numplayers = 1;
        d_net.doomcom.numnodes = 1;
        d_net.doomcom.deathmatch = 1;
        d_net.doomcom.consoleplayer = 0;
        return;
    }

    if (builtin.os.tag == .windows) I_Error("Net games are not supported on Windows yet", .{});

    g_game.netgame = true;

    // parse player number and host list
    d_net.doomcom.consoleplayer = m_argv.myargs[i + 1][0] - '1';

    d_net.doomcom.numnodes = 1;      // this node for sure

    i += 2; // advance past -net and its first arg
    for (m_argv.myargs[i..]) |arg| {
        if (arg[0] == '-') break;
        const numnodes: usize = @intCast(d_net.doomcom.numnodes);

        sendaddress[numnodes].family = std.c.AF.INET;
        sendaddress[numnodes].port = mem.nativeToBig(u16, DOOMPORT);
        if (arg[0] == '.') {
            const ip = std.Io.net.Ip4Address.parse(arg[1..], 0) catch |err|
                I_Error("-net: bad address {s}: {s}", .{ arg[1..], @errorName(err) });
            sendaddress[numnodes].addr = @bitCast(ip.bytes);
        } else {
            const hints: std.c.addrinfo = .{
                .flags = .{},
                .family = std.c.AF.INET,
                .socktype = std.c.SOCK.DGRAM,
                .protocol = 0,
                .addrlen = 0,
                .canonname = null,
                .addr = null,
                .next = null,
            };
            var res: ?*std.c.addrinfo = null;
            const rc = std.c.getaddrinfo(arg.ptr, null, &hints, &res);
            if (@backingInt(rc) != 0)
                I_Error("-net: couldn't find {s}: {s}", .{ arg, std.mem.span(std.c.gai_strerror(rc)) });
            defer std.c.freeaddrinfo(res.?);

            const sin: *const std.c.sockaddr.in = @ptrCast(@alignCast(res.?.addr.?));
            sendaddress[numnodes].addr = sin.addr; // what now about taking this as a sockaddr.in?
        }

        d_net.doomcom.numnodes += 1;
    }

    d_net.doomcom.id = d_net.DOOMCOM_ID;
    d_net.doomcom.numplayers = d_net.doomcom.numnodes;

    // build message to receive
    insocket = UDPsocket();
    BindToLocalPort(insocket, mem.nativeToBig(u16, DOOMPORT));
    const flags = std.c.fcntl(insocket, std.c.F.GETFL);
    _ = std.c.fcntl(insocket, std.c.F.SETFL, flags | @as(c_int, @bitCast(std.c.O{ .NONBLOCK = true })));

    sendsocket = UDPsocket();
}


pub fn I_NetCmd() void {
    if (builtin.os.tag == .windows) I_Error("Net games are not supported on Windows yet", .{});

    if (d_net.doomcom.command == d_net.CMD_SEND) {
        PacketSend();
    } else if (d_net.doomcom.command == d_net.CMD_GET) {
        PacketGet();
    } else {
        I_Error("Bad net cmd: {d}", .{ d_net.doomcom.command });
    }
}
