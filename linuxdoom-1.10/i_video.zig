const c = @import("c_glfw");

const builtin = @import("builtin");
const std = @import("std");
const i_system = @import("i_system.zig");
const D_PostEvent = @import("d_main.zig").D_PostEvent;
const Event = @import("d_main.zig").Event;
const I_Quit = @import("i_system.zig").I_Quit;
const doomdef = @import("doomdef.zig");
const v_video = @import("v_video.zig");
const SCREENWIDTH = doomdef.SCREENWIDTH;
const SCREENHEIGHT = doomdef.SCREENHEIGHT;

// c.PFNGL...PROC are optional function pointers. This strips the optional.
fn Proc(comptime T: type) type {
    return @typeInfo(T).optional.child;
}

const GlProcs = struct {
    glActiveTexture: Proc(c.PFNGLACTIVETEXTUREPROC),
    glAttachShader: Proc(c.PFNGLATTACHSHADERPROC),
    glBindBuffer: Proc(c.PFNGLBINDBUFFERPROC),
    glBindTexture: Proc(c.PFNGLBINDTEXTUREPROC),
    glBindVertexArray: Proc(c.PFNGLBINDVERTEXARRAYPROC),
    glBufferData: Proc(c.PFNGLBUFFERDATAPROC),
    glClear: Proc(c.PFNGLCLEARPROC),
    glCompileShader: Proc(c.PFNGLCOMPILESHADERPROC),
    glCreateProgram: Proc(c.PFNGLCREATEPROGRAMPROC),
    glCreateShader: Proc(c.PFNGLCREATESHADERPROC),
    glDeleteShader: Proc(c.PFNGLDELETESHADERPROC),
    glDrawArrays: Proc(c.PFNGLDRAWARRAYSPROC),
    glEnableVertexAttribArray: Proc(c.PFNGLENABLEVERTEXATTRIBARRAYPROC),
    glGenBuffers: Proc(c.PFNGLGENBUFFERSPROC),
    glGenTextures: Proc(c.PFNGLGENTEXTURESPROC),
    glGenVertexArrays: Proc(c.PFNGLGENVERTEXARRAYSPROC),
    glGetProgramInfoLog: Proc(c.PFNGLGETPROGRAMINFOLOGPROC),
    glGetProgramiv: Proc(c.PFNGLGETPROGRAMIVPROC),
    glGetShaderInfoLog: Proc(c.PFNGLGETSHADERINFOLOGPROC),
    glGetShaderiv: Proc(c.PFNGLGETSHADERIVPROC),
    glGetString: Proc(c.PFNGLGETSTRINGPROC),
    glGetUniformLocation: Proc(c.PFNGLGETUNIFORMLOCATIONPROC),
    glLinkProgram: Proc(c.PFNGLLINKPROGRAMPROC),
    glShaderSource: Proc(c.PFNGLSHADERSOURCEPROC),
    glTexImage1D: Proc(c.PFNGLTEXIMAGE1DPROC),
    glTexImage2D: Proc(c.PFNGLTEXIMAGE2DPROC),
    glTexParameteri: Proc(c.PFNGLTEXPARAMETERIPROC),
    glUniform1i: Proc(c.PFNGLUNIFORM1IPROC),
    glUniformMatrix4fv: Proc(c.PFNGLUNIFORMMATRIX4FVPROC),
    glUseProgram: Proc(c.PFNGLUSEPROGRAMPROC),
    glVertexAttribPointer: Proc(c.PFNGLVERTEXATTRIBPOINTERPROC),
    glViewport: Proc(c.PFNGLVIEWPORTPROC),

    fn load(self: *GlProcs) void {
        inline for (comptime std.meta.fieldNames(GlProcs)) |name| {
            @field(self, name) = @ptrCast(c.glfwGetProcAddress(name) orelse
                i_system.I_Error("I_InitGraphics: OpenGL function {s} not found", .{name}));
        }
    }
};

var gl_procs: GlProcs = undefined;
const gl = if (builtin.os.tag == .windows) &gl_procs else c;

const screenVertexShaderSource = [1][*]const u8{
    \\#version 330 core
    \\layout (location = 0) in vec4 vertex;
    \\
    \\out vec2 TexCoords;
    \\
    \\uniform mat4 projection;
    \\
    \\void main()
    \\{
    \\   TexCoords = vertex.zw;
    \\   gl_Position = projection * vec4(vertex.xy, 0.0, 1.0);
    \\}
};

const screenFragmentShaderSource = [1][*]const u8{
    \\#version 330 core
    \\in vec2 TexCoords;
    \\out vec4 color;
    \\
    \\uniform usampler2D screen;
    \\uniform sampler1D palette;
    \\
    \\void main()
    \\{
    \\   uint paletteIndex = texture(screen, TexCoords).r;
    \\   color = texelFetch(palette, int(paletteIndex), 0);
    \\}
};

var shaderProgram: c.GLuint = undefined;

const projectionMatrix = [_]f32{
    2.0, 0.0, 0.0, -1.0,
    0.0, -2.0, 0.0, 1.0,
    0.0, 0.0, 0.5, 0.0,
    0.0, 0.0, 0.0, 1.0,
};

var screenTexture: c.GLuint = undefined;
var paletteTexture: c.GLuint = undefined;
var screenQuadVAO: c.GLuint = undefined;

var mainWindow: ?*c.GLFWwindow = null;

const GLFWCallback = struct {
    pub fn Error(err: c_int, description: [*c]const u8) callconv(.c) void {
        const stderr = i_system.stderr();
        stderr.print("I_GLFWErrorCallback: {} {s}\n", .{err, description}) catch {};
    }

    pub fn FramebufferSize(_: ?*c.GLFWwindow, width: c_int, height: c_int) callconv(.c) void {
        // Keep 4:3 and center it. Maximizing on Windows ignores the window's aspect ratio.
        const w = @min(width, @divTrunc(height * 4, 3));
        const h = @min(height, @divTrunc(width * 3, 4));
        gl.glViewport(@divTrunc(width - w, 2), @divTrunc(height - h, 2), w, h);
    }

    pub fn Key(window: ?*c.GLFWwindow, glfw_key: c_int, scancode: c_int, action: c_int, mods: c_int) callconv(.c) void {
        _ = mods;
        _ = scancode;
        _ = window;

        const key = translateKey(glfw_key);
        D_PostEvent(switch (action) {
            c.GLFW_PRESS,
            c.GLFW_REPEAT,
            => .{ .key_down = key },
            else => .{ .key_up = key },
        });
    }

    pub fn MouseButton(window: ?*c.GLFWwindow, button: c_int, action: c_int, mods: c_int) callconv(.c) void {
        _ = mods;
        _ = action;
        _ = button;
        const mb_left: c_int = if (c.glfwGetMouseButton(window, c.GLFW_MOUSE_BUTTON_LEFT) == c.GLFW_PRESS) 1 else 0;
        const mb_right: c_int = if (c.glfwGetMouseButton(window, c.GLFW_MOUSE_BUTTON_RIGHT) == c.GLFW_PRESS) 2 else 0;
        const mb_middle: c_int = if (c.glfwGetMouseButton(window, c.GLFW_MOUSE_BUTTON_MIDDLE) == c.GLFW_PRESS) 4 else 0;

        D_PostEvent(.{ .mouse = .{
            .buttons = mb_left | mb_right | mb_middle,
            .dx = 0,
            .dy = 0,
        }});
    }

    pub var validLastCursorPos = false;
    var last_x: f64 = 0;
    var last_y: f64 = 0;

    pub fn CursorPosition(window: ?*c.GLFWwindow, xpos: f64, ypos: f64) callconv(.c) void {
        const MOUSE_SENSITIVITY_FACTOR = 4.0;

        const dx = xpos - last_x;
        const dy = ypos - last_y;

        last_x = xpos;
        last_y = ypos;

        if (!validLastCursorPos) {
            validLastCursorPos = true;
            return; // skip this dx, dy because it is bogus
        }

        const mb_left: c_int = if (c.glfwGetMouseButton(window, c.GLFW_MOUSE_BUTTON_LEFT) == c.GLFW_PRESS) 1 else 0;
        const mb_right: c_int = if (c.glfwGetMouseButton(window, c.GLFW_MOUSE_BUTTON_RIGHT) == c.GLFW_PRESS) 2 else 0;
        const mb_middle: c_int = if (c.glfwGetMouseButton(window, c.GLFW_MOUSE_BUTTON_MIDDLE) == c.GLFW_PRESS) 4 else 0;

        D_PostEvent(.{ .mouse = .{
            .buttons = mb_left | mb_right | mb_middle,
            .dx = @trunc(dx * MOUSE_SENSITIVITY_FACTOR),
            .dy = @trunc(-dy * MOUSE_SENSITIVITY_FACTOR),
        }});
    }
};

pub fn I_InitGraphics() void {
    const stderr = i_system.stderr();
    stderr.print("I_InitGraphics\n", .{}) catch {};

    if (c.glfwInit() == c.GLFW_FALSE) {
        stderr.print("I_InitGraphics: Could not initialize GLFW\n", .{}) catch {};
        I_Quit();
    }

    c.glfwWindowHint(c.GLFW_CONTEXT_VERSION_MAJOR, 3);
    c.glfwWindowHint(c.GLFW_CONTEXT_VERSION_MINOR, 3);
    c.glfwWindowHint(c.GLFW_OPENGL_PROFILE, c.GLFW_OPENGL_CORE_PROFILE);

    if (builtin.target.os.tag.isDarwin()) {
        c.glfwWindowHint(c.GLFW_OPENGL_FORWARD_COMPAT, c.GL_TRUE);
    }

    c.glfwWindowHint(c.GLFW_SCALE_TO_MONITOR, c.GLFW_TRUE);

    _ = c.glfwSetErrorCallback(&GLFWCallback.Error);

    const window = c.glfwCreateWindow(3 * SCREENWIDTH, 3 * SCREENWIDTH * 3 / 4, "Doom", null, null);
    if (window == null) {
        stderr.print("I_InitGraphics: Could not create window\n", .{}) catch {};
        c.glfwTerminate();
        I_Quit();
    }
    mainWindow = window;

    c.glfwSetWindowSizeLimits(window, SCREENWIDTH, SCREENWIDTH * 3 / 4, c.GLFW_DONT_CARE, c.GLFW_DONT_CARE);
    c.glfwSetWindowAspectRatio(window, 4, 3);
    c.glfwSetInputMode(window, c.GLFW_CURSOR, c.GLFW_CURSOR_DISABLED);

    _ = c.glfwSetKeyCallback(window, &GLFWCallback.Key);
    _ = c.glfwSetMouseButtonCallback(window, &GLFWCallback.MouseButton);
    _ = c.glfwSetCursorPosCallback(window, &GLFWCallback.CursorPosition);

    c.glfwMakeContextCurrent(window);

    if (builtin.os.tag == .windows) gl_procs.load();

    _ = c.glfwSetFramebufferSizeCallback(window, &GLFWCallback.FramebufferSize);

    const platform = switch (c.glfwGetPlatform()) {
        c.GLFW_PLATFORM_WIN32 => "Win32",
        c.GLFW_PLATFORM_COCOA => "Cocoa",
        c.GLFW_PLATFORM_WAYLAND => "Wayland",
        c.GLFW_PLATFORM_X11 => "X11",
        c.GLFW_PLATFORM_NULL => "Null",
        else => "unknown",
    };
    stderr.print("I_InitGraphics: GLFW {s}\n", .{c.glfwGetVersionString()}) catch {};
    stderr.print("I_InitGraphics: GLFW platform {s}\n", .{platform}) catch {};
    stderr.print("I_InitGraphics: OpenGL {s}, renderer '{s}'\n", .{
        gl.glGetString(c.GL_VERSION),
        gl.glGetString(c.GL_RENDERER),
    }) catch {};

    // Load and compile shaders
    const vertexShader = gl.glCreateShader(c.GL_VERTEX_SHADER);
    gl.glShaderSource(vertexShader, 1, &screenVertexShaderSource, null);
    gl.glCompileShader(vertexShader);

    var success: c.GLint = undefined;
    var infoLog: [511:0]u8 = undefined;
    gl.glGetShaderiv(vertexShader, c.GL_COMPILE_STATUS, &success);
    if (success == c.GL_FALSE) {
        gl.glGetShaderInfoLog(vertexShader, 512, null, &infoLog);
        stderr.print("I_InitGraphics: Failed to compile vertex shader\n\t{s}\n", .{infoLog}) catch {};
        c.glfwTerminate();
        I_Quit();
    }

    const fragmentShader = gl.glCreateShader(c.GL_FRAGMENT_SHADER);
    gl.glShaderSource(fragmentShader, 1, &screenFragmentShaderSource, null);
    gl.glCompileShader(fragmentShader);

    gl.glGetShaderiv(fragmentShader, c.GL_COMPILE_STATUS, &success);
    if (success == c.GL_FALSE) {
        gl.glGetShaderInfoLog(fragmentShader, 512, null, &infoLog);
        stderr.print("I_InitGraphics: Failed to compile fragment shader\n\t{s}\n", .{infoLog}) catch {};
        c.glfwTerminate();
        I_Quit();
    }

    shaderProgram = gl.glCreateProgram();
    gl.glAttachShader(shaderProgram, vertexShader);
    gl.glAttachShader(shaderProgram, fragmentShader);
    gl.glLinkProgram(shaderProgram);

    gl.glGetProgramiv(shaderProgram, c.GL_LINK_STATUS, &success);
    if (success == c.GL_FALSE) {
        gl.glGetProgramInfoLog(shaderProgram, 512, null, &infoLog);
        stderr.print("I_InitGraphics: Failed to link shader program\n\t{s}\n", .{infoLog}) catch {};
        c.glfwTerminate();
        I_Quit();
    }

    gl.glDeleteShader(vertexShader);
    gl.glDeleteShader(fragmentShader);

    // Set up screen quad for rendering screen texture to ortho projected quad
    var VBO: c.GLuint = undefined;
    const vertices = [_]f32{
        // pos      // tex
        0.0, 1.0, 0.0, 1.0,
        1.0, 0.0, 1.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 

        0.0, 1.0, 0.0, 1.0,
        1.0, 1.0, 1.0, 1.0,
        1.0, 0.0, 1.0, 0.0,
    };

    gl.glGenVertexArrays(1, &screenQuadVAO);
    gl.glGenBuffers(1, &VBO);

    gl.glBindBuffer(c.GL_ARRAY_BUFFER, VBO);
    gl.glBufferData(c.GL_ARRAY_BUFFER, @sizeOf(@TypeOf(vertices)), &vertices, c.GL_STATIC_DRAW);

    gl.glBindVertexArray(screenQuadVAO);
    gl.glEnableVertexAttribArray(0);
    gl.glVertexAttribPointer(0, 4, c.GL_FLOAT, c.GL_FALSE, 4 * @sizeOf(f32), null);
    gl.glBindBuffer(c.GL_ARRAY_BUFFER, 0);
    gl.glBindVertexArray(0);

    // Set up screen and palette textures
    gl.glGenTextures(1, &screenTexture);
    gl.glBindTexture(c.GL_TEXTURE_2D, screenTexture);
    gl.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MIN_FILTER, c.GL_NEAREST);
    gl.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MAG_FILTER, c.GL_NEAREST);

    gl.glGenTextures(1, &paletteTexture);
    gl.glBindTexture(c.GL_TEXTURE_1D, paletteTexture);
    gl.glTexParameteri(c.GL_TEXTURE_1D, c.GL_TEXTURE_MIN_FILTER, c.GL_NEAREST);
    gl.glTexParameteri(c.GL_TEXTURE_1D, c.GL_TEXTURE_MAG_FILTER, c.GL_NEAREST);

    // Shader uses screen as texture 0 and palette as texture 1
    gl.glUseProgram(shaderProgram);
    gl.glUniform1i(gl.glGetUniformLocation(shaderProgram, "screen"), 0);
    gl.glUniform1i(gl.glGetUniformLocation(shaderProgram, "palette"), 1);
    gl.glUniformMatrix4fv(gl.glGetUniformLocation(shaderProgram, "projection"), 1, c.GL_TRUE, &projectionMatrix);
}

pub fn I_ShutdownGraphics() void {
    c.glfwTerminate();
}

pub fn I_PauseMouseCapture() void {
    c.glfwSetInputMode(mainWindow, c.GLFW_CURSOR, c.GLFW_CURSOR_NORMAL);
    _ = c.glfwSetMouseButtonCallback(mainWindow, null);
    _ = c.glfwSetCursorPosCallback(mainWindow, null);
}

pub fn I_ResumeMouseCapture() void {
    GLFWCallback.validLastCursorPos = false;
    c.glfwSetInputMode(mainWindow, c.GLFW_CURSOR, c.GLFW_CURSOR_DISABLED);
    _ = c.glfwSetMouseButtonCallback(mainWindow, GLFWCallback.MouseButton);
    _ = c.glfwSetCursorPosCallback(mainWindow, GLFWCallback.CursorPosition);
}


//
// I_StartFrame
//
pub fn I_StartFrame() void {
    // er?
}

//
// I_RequestQuit
// Like clicking the window's close button: the next I_StartTic quits.
// Safe to call from any thread or a signal handler.
//
pub fn I_RequestQuit() void {
    c.glfwSetWindowShouldClose(mainWindow, c.GLFW_TRUE);
}

//
// I_StartTic
//
pub fn I_StartTic() void {
    if (mainWindow == null) {
        return;
    }

    if (c.glfwWindowShouldClose(mainWindow) == c.GLFW_TRUE) {
        I_Quit();
    }

    c.glfwPollEvents();
}

//
// I_UpdateNoBlit
//
pub fn I_UpdateNoBlit() void {
    // what is this?
}

//
// I_FinishUpdate
//
pub fn I_FinishUpdate() void {
    gl.glClear(c.GL_COLOR_BUFFER_BIT);
    gl.glUseProgram(shaderProgram);

    gl.glActiveTexture(c.GL_TEXTURE0);
    gl.glBindTexture(c.GL_TEXTURE_2D, screenTexture);
    gl.glTexImage2D(c.GL_TEXTURE_2D, 0, c.GL_R8UI, SCREENWIDTH, SCREENHEIGHT, 0, c.GL_RED_INTEGER, c.GL_UNSIGNED_BYTE, &v_video.screens[0]);
    gl.glActiveTexture(c.GL_TEXTURE1);
    gl.glBindTexture(c.GL_TEXTURE_1D, paletteTexture);

    gl.glBindVertexArray(screenQuadVAO);
    gl.glDrawArrays(c.GL_TRIANGLES, 0, 6);
    gl.glBindVertexArray(0);

    c.glfwSwapBuffers(mainWindow);
}

//
// I_SetPalette
//
var palette: [3*256]u8 = undefined;
pub fn I_SetPalette(pal: [*]u8) void {
    var i: usize = 0;
    while (i < 3*256) : (i += 3) {
        palette[i+0] = v_video.gammatable[@intCast(v_video.usegamma)][pal[i+0]];
        palette[i+1] = v_video.gammatable[@intCast(v_video.usegamma)][pal[i+1]];
        palette[i+2] = v_video.gammatable[@intCast(v_video.usegamma)][pal[i+2]];
    }

    gl.glBindTexture(c.GL_TEXTURE_1D, paletteTexture);
    gl.glTexImage1D(c.GL_TEXTURE_1D, 0, c.GL_RGBA, 256, 0, c.GL_RGB, c.GL_UNSIGNED_BYTE, &palette);
    gl.glTexParameteri(c.GL_TEXTURE_1D, c.GL_TEXTURE_MIN_FILTER, c.GL_NEAREST);
    gl.glTexParameteri(c.GL_TEXTURE_1D, c.GL_TEXTURE_MAG_FILTER, c.GL_NEAREST);
}

fn translateKey(glfw_key: c_int) c_int {
    return switch (glfw_key) {
        // Function keys
        c.GLFW_KEY_ESCAPE => doomdef.KEY_ESCAPE,
        c.GLFW_KEY_ENTER => doomdef.KEY_ENTER,
        c.GLFW_KEY_TAB => doomdef.KEY_TAB,
        c.GLFW_KEY_BACKSPACE => doomdef.KEY_BACKSPACE,
        c.GLFW_KEY_INSERT => 0, // Unsupported key
        c.GLFW_KEY_DELETE => 0, // Unsupported key
        c.GLFW_KEY_RIGHT => doomdef.KEY_RIGHTARROW,
        c.GLFW_KEY_LEFT => doomdef.KEY_LEFTARROW,
        c.GLFW_KEY_DOWN => doomdef.KEY_DOWNARROW,
        c.GLFW_KEY_UP => doomdef.KEY_UPARROW,
        c.GLFW_KEY_PAGE_UP => 0, // Unsupported key
        c.GLFW_KEY_PAGE_DOWN => 0, // Unsupported key
        c.GLFW_KEY_HOME => 0, // Unsupported key
        c.GLFW_KEY_END => 0, // Unsupported key
        c.GLFW_KEY_CAPS_LOCK => 0, // Unsupported key
        c.GLFW_KEY_SCROLL_LOCK => 0, // Unsupported key
        c.GLFW_KEY_NUM_LOCK => 0, // Unsupported key
        c.GLFW_KEY_PRINT_SCREEN => 0, // Unsupported key
        c.GLFW_KEY_PAUSE => doomdef.KEY_PAUSE,
        c.GLFW_KEY_F1 => doomdef.KEY_F1,
        c.GLFW_KEY_F2 => doomdef.KEY_F2,
        c.GLFW_KEY_F3 => doomdef.KEY_F3,
        c.GLFW_KEY_F4 => doomdef.KEY_F4,
        c.GLFW_KEY_F5 => doomdef.KEY_F5,
        c.GLFW_KEY_F6 => doomdef.KEY_F6,
        c.GLFW_KEY_F7 => doomdef.KEY_F7,
        c.GLFW_KEY_F8 => doomdef.KEY_F8,
        c.GLFW_KEY_F9 => doomdef.KEY_F9,
        c.GLFW_KEY_F10 => doomdef.KEY_F10,
        c.GLFW_KEY_F11 => doomdef.KEY_F11,
        c.GLFW_KEY_F12 => doomdef.KEY_F12,
        c.GLFW_KEY_F13 => 0, // Unsupported key
        c.GLFW_KEY_F14 => 0, // Unsupported key
        c.GLFW_KEY_F15 => 0, // Unsupported key
        c.GLFW_KEY_F16 => 0, // Unsupported key
        c.GLFW_KEY_F17 => 0, // Unsupported key
        c.GLFW_KEY_F18 => 0, // Unsupported key
        c.GLFW_KEY_F19 => 0, // Unsupported key
        c.GLFW_KEY_F20 => 0, // Unsupported key
        c.GLFW_KEY_F21 => 0, // Unsupported key
        c.GLFW_KEY_F22 => 0, // Unsupported key
        c.GLFW_KEY_F23 => 0, // Unsupported key
        c.GLFW_KEY_F24 => 0, // Unsupported key
        c.GLFW_KEY_F25 => 0, // Unsupported key
        c.GLFW_KEY_KP_0 => '0',
        c.GLFW_KEY_KP_1 => '1',
        c.GLFW_KEY_KP_2 => '2',
        c.GLFW_KEY_KP_3 => '3',
        c.GLFW_KEY_KP_4 => '4',
        c.GLFW_KEY_KP_5 => '5',
        c.GLFW_KEY_KP_6 => '6',
        c.GLFW_KEY_KP_7 => '7',
        c.GLFW_KEY_KP_8 => '8',
        c.GLFW_KEY_KP_9 => '9',
        c.GLFW_KEY_KP_DECIMAL => '.',
        c.GLFW_KEY_KP_DIVIDE => '/',
        c.GLFW_KEY_KP_MULTIPLY => '*',
        c.GLFW_KEY_KP_SUBTRACT => doomdef.KEY_MINUS,
        c.GLFW_KEY_KP_ADD => '+',
        c.GLFW_KEY_KP_ENTER => '\n',
        c.GLFW_KEY_KP_EQUAL => doomdef.KEY_EQUALS,
        c.GLFW_KEY_LEFT_SHIFT => doomdef.KEY_RSHIFT, // Doom uses right shift key code for both shifts
        c.GLFW_KEY_LEFT_CONTROL => doomdef.KEY_RCTRL, // Doom uses right control key code for both controls
        c.GLFW_KEY_LEFT_ALT => doomdef.KEY_RALT, // Doom uses right alt key code for both alts
        c.GLFW_KEY_LEFT_SUPER => 0, // Unsupported key
        c.GLFW_KEY_RIGHT_SHIFT => doomdef.KEY_RSHIFT,
        c.GLFW_KEY_RIGHT_CONTROL => doomdef.KEY_RCTRL,
        c.GLFW_KEY_RIGHT_ALT => doomdef.KEY_LALT,
        c.GLFW_KEY_RIGHT_SUPER => 0, // Unsupported key
        c.GLFW_KEY_MENU => 0, // Unsupported key

        // Printable keys -- Doom uses the same value
        c.GLFW_KEY_SPACE,
        c.GLFW_KEY_APOSTROPHE,
        c.GLFW_KEY_COMMA,
        c.GLFW_KEY_MINUS,
        c.GLFW_KEY_PERIOD,
        c.GLFW_KEY_SLASH,
        c.GLFW_KEY_0,
        c.GLFW_KEY_1,
        c.GLFW_KEY_2,
        c.GLFW_KEY_3,
        c.GLFW_KEY_4,
        c.GLFW_KEY_5,
        c.GLFW_KEY_6,
        c.GLFW_KEY_7,
        c.GLFW_KEY_8,
        c.GLFW_KEY_9,
        c.GLFW_KEY_SEMICOLON,
        c.GLFW_KEY_EQUAL,
        c.GLFW_KEY_A,
        c.GLFW_KEY_B,
        c.GLFW_KEY_C,
        c.GLFW_KEY_D,
        c.GLFW_KEY_E,
        c.GLFW_KEY_F,
        c.GLFW_KEY_G,
        c.GLFW_KEY_H,
        c.GLFW_KEY_I,
        c.GLFW_KEY_J,
        c.GLFW_KEY_K,
        c.GLFW_KEY_L,
        c.GLFW_KEY_M,
        c.GLFW_KEY_N,
        c.GLFW_KEY_O,
        c.GLFW_KEY_P,
        c.GLFW_KEY_Q,
        c.GLFW_KEY_R,
        c.GLFW_KEY_S,
        c.GLFW_KEY_T,
        c.GLFW_KEY_U,
        c.GLFW_KEY_V,
        c.GLFW_KEY_W,
        c.GLFW_KEY_X,
        c.GLFW_KEY_Y,
        c.GLFW_KEY_Z,
        c.GLFW_KEY_LEFT_BRACKET,
        c.GLFW_KEY_BACKSLASH,
        c.GLFW_KEY_RIGHT_BRACKET,
        c.GLFW_KEY_GRAVE_ACCENT,
        c.GLFW_KEY_WORLD_1,
        c.GLFW_KEY_WORLD_2,
            => std.ascii.toLower(@intCast(glfw_key)),

        else => 0, // Unknown or unsupported key
    };
}
