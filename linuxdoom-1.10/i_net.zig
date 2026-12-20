const std = @import("std");
const mem = std.mem;
const net = std.Io.net;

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

// One socket both sends and receives, so a packet's source port is the port
// its sender listens on.
var socket: net.Socket = undefined;

var sendaddress: [d_net.MAXNETNODES]net.IpAddress = undefined;

const Packet = struct {
    from: net.IpAddress,
    len: usize,
    data: DoomData,
};

// Filled by receivePackets, emptied by PacketGet.
var packetbuffer: [64]net.Socket.ReceiveError!Packet = undefined;
var packets: std.Io.Queue(net.Socket.ReceiveError!Packet) = .init(&packetbuffer);

// Runs as a concurrent task, because std.Io has no non-blocking receive that
// works on Windows as of Zig 0.17.
fn receivePackets(io: std.Io) void {
    while (true) {
        var packet: Packet = undefined;
        if (socket.receive(io, mem.asBytes(&packet.data))) |message| {
            packet.from = message.from;
            packet.len = message.data.len;
            packets.putOne(io, packet) catch return;
        } else |err| switch (err) {
            // An earlier send reached a machine that isn't listening yet
            // (Windows only), or a packet that's too big to be ours.
            error.PortUnreachable,
            error.ConnectionResetByPeer,
            error.MessageOversize,
            => {},
            else => {
                packets.putOne(io, err) catch {};
                return;
            },
        }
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
    socket.send(i_system.io, &sendaddress[@intCast(d_net.doomcom.remotenode)], bytes) catch {};
    // Send errors are ignored, as they were in the original:
    // I_Error("SendPacket error: {s}", .{ strerror(errno) });
}


//
// PacketGet
//
fn PacketGet() void {
    var received: [1]net.Socket.ReceiveError!Packet = undefined;
    // A minimum of 0 means don't wait.
    const count = packets.getUncancelable(i_system.io, &received, 0) catch 0;
    if (count == 0) {
        d_net.doomcom.remotenode = -1; // no packet
        return;
    }
    const packet = received[0] catch |err| I_Error("GetPacket: {s}", .{ @errorName(err) });
    const sw = &packet.data;

    const S = struct { var first = true; };
    if (S.first) {
        const stdout = i_system.stdout();
        stdout.print("len={}:p=[0x{x} 0x{x}] \n", .{
            packet.len,
            mem.bytesAsValue(c_int, mem.asBytes(sw)[0..4]).*,
            mem.bytesAsValue(c_int, mem.asBytes(sw)[4..8]).*,
        }) catch unreachable;
        S.first = false;
    }

    // find remote node number (node 0 is this machine and has no address)
    for (1..@intCast(d_net.doomcom.numnodes)) |i| {
        if (packet.from.eql(&sendaddress[i])) {
            d_net.doomcom.remotenode = @intCast(i);   // good packet from a game player
            break;
        }
    } else {
        // packet is not from one of the players (new game broadcast)
        d_net.doomcom.remotenode = -1;                // no packet
        return;
    }

    if (sw.numtics > d_net.BACKUPTICS) {
        d_net.doomcom.remotenode = -1; // malformed packet
        return;
    }
    d_net.doomcom.datalength = @intCast(packet.len);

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

/// Takes "host", "host:port", ".1.2.3.4", or ".1.2.3.4:port"
fn resolveHost(arg: []const u8) !net.IpAddress {
    const colon = mem.findScalarLast(u8, arg, ':');
    const host = arg[0 .. colon orelse arg.len];
    const port = if (colon) |i| try std.fmt.parseInt(u16, arg[i + 1 ..], 10) else DOOMPORT;

    if (mem.startsWith(u8, host, ".")) return .parseIp4(host[1..], port);

    // lookup never blocks on a queue with room for 16 results
    var buffer: [16]net.HostName.LookupResult = undefined;
    var results: std.Io.Queue(net.HostName.LookupResult) = .init(&buffer);
    const name: net.HostName = try .init(host);
    try name.lookup(i_system.io, &results, .{ .port = port, .family = .ip4 });

    while (results.getOneUncancelable(i_system.io)) |result| switch (result) {
        .address => |address| return address,
        .canonical_name => {},
    } else |_| return error.UnknownHostName;
}

//
// I_InitNetwork
//
pub fn I_InitNetwork() void {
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

    g_game.netgame = true;

    // parse player number and host list
    d_net.doomcom.consoleplayer = m_argv.myargs[i + 1][0] - '1';

    d_net.doomcom.numnodes = 1;      // this node for sure

    i += 2; // advance past -net and its first arg
    for (m_argv.myargs[i..]) |arg| {
        if (arg[0] == '-') break;
        const numnodes: usize = @intCast(d_net.doomcom.numnodes);

        sendaddress[numnodes] = resolveHost(arg) catch |err|
            I_Error("-net: couldn't find {s}: {s}", .{ arg, @errorName(err) });

        d_net.doomcom.numnodes += 1;
    }

    d_net.doomcom.id = d_net.DOOMCOM_ID;
    d_net.doomcom.numplayers = d_net.doomcom.numnodes;

    const io = i_system.io;
    const listenaddress: net.IpAddress = .{ .ip4 = .unspecified(DOOMPORT) };
    socket = listenaddress.bind(io, .{ .mode = .dgram, .protocol = .udp }) catch |err|
        I_Error("can't listen on port {d}: {s}", .{ DOOMPORT, @errorName(err) });

    // Never awaited: it runs until the process exits.
    _ = io.concurrent(receivePackets, .{io}) catch |err|
        I_Error("can't start the network receiver: {s}", .{ @errorName(err) });
}


pub fn I_NetCmd() void {
    if (d_net.doomcom.command == d_net.CMD_SEND) {
        PacketSend();
    } else if (d_net.doomcom.command == d_net.CMD_GET) {
        PacketGet();
    } else {
        I_Error("Bad net cmd: {d}", .{ d_net.doomcom.command });
    }
}
