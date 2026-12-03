{*******************************************************************************
  uDataSetGLESFilter.pas v0.2
  Cross-platform OpenGL Compute Shader filter for TDataSet.
  Windows: Desktop OpenGL 4.3 Core (WGL headless)
  Android/Linux: OpenGL ES 3.1 (headless EGL + Pbuffer)
  Zero VCL/FMX dependencies. 
  Author:  Lara Miriam Tamy Reschke / LaMitaOne
*******************************************************************************}
unit uDataSetGLESFilter;

interface

uses
  System.SysUtils, System.Classes, System.Generics.Collections, Data.DB
  {$IFDEF MSWINDOWS}
  , Winapi.Windows, Winapi.OpenGL, Winapi.OpenGLext
  {$ELSE}
  , Posix.Dlfcn
  {$ENDIF};

{$IFNDEF MSWINDOWS}
type
  GLuint     = UInt32;
  GLint      = Int32;
  GLenum     = UInt32;
  GLbitfield = UInt32;
  GLsizei    = Int32;
  GLsizeiptr = NativeInt;
  GLfloat    = Single;
  GLboolean  = Byte;
  PGLuint    = ^GLuint;
  PGLint     = ^GLint;
{$ENDIF}

type
  TGPUDataRow = packed record
    RecNo: Int32;
    Category: Int32;
    Amount: Single;
    Reserved: Int32;
    TextPack0: UInt32;
    TextPack1: UInt32;
    TextPack2: UInt32;
    TextPack3: UInt32;
  end;
  PGPUDataRow = ^TGPUDataRow;

  TDataSetGLESFilter = class
  private
    FInitialized: Boolean;
    FProgram: GLuint;
    FInputSSBO, FOutputSSBO, FCounterSSBO: GLuint;
    FRowCount, FMaxResults: Integer;
    FLocRowCount, FLocCategory, FLocMinAmount, FLocSearchLen, FLocSearchPack: GLint;
    {$IFDEF MSWINDOWS}
    FDummyWnd: HWND; FDC: HDC; FRC: HGLRC;
    procedure InitHeadlessGL;
    procedure CleanupGL;
    {$ELSE}
    FEGLDisplay: Pointer; FEGLSurface: Pointer; FEGLContext: Pointer;
    procedure InitHeadlessGL;
    procedure CleanupGL;
    {$ENDIF}
    function CompileComputeShader(const ASource: string): GLuint;
    class procedure PackText16(const AText: string; out P0, P1, P2, P3: UInt32); static;
    procedure ReadCounter(out ACount: UInt32);
  public
    constructor Create(AMaxResults: Integer = 50000);
    destructor Destroy; override;
    procedure Attach(ADataSet: TDataSet; const ACatField, AAmountField, ATextField: string);
    function Filter(const ASearchText: string; ACategory: Integer; AMinAmount: Single;
      out ATotalMatches: Integer): TArray<Integer>;
    property IsReady: Boolean read FInitialized;
    property RowCount: Integer read FRowCount;
    property MaxResults: Integer read FMaxResults;
  end;

implementation

const
  GL_COMPUTE_SHADER = $91B9;
  GL_SHADER_STORAGE_BUFFER = $90D2;
  GL_SHADER_STORAGE_BARRIER_BIT = $00002000;
  GL_DYNAMIC_COPY = $88EA;
  GL_MAP_READ_BIT = $0001;
  GL_MAP_WRITE_BIT = $0002;
  GL_MAP_INVALIDATE_BUFFER_BIT = $0008;
  GL_COMPILE_STATUS              = $8B81;
  GL_INFO_LOG_LENGTH             = $8B84;
  GL_STATIC_DRAW                 = $88E4;

{$IFDEF MSWINDOWS}
  WGL_CONTEXT_MAJOR_VERSION_ARB = $2091;
  WGL_CONTEXT_MINOR_VERSION_ARB = $2092;
  WGL_CONTEXT_PROFILE_MASK_ARB = $9126;
  WGL_CONTEXT_CORE_PROFILE_BIT_ARB = $00000001;
{$ELSE}
  EGL_DEFAULT_DISPLAY = nil;
  EGL_NO_CONTEXT = nil;
  EGL_NO_SURFACE = nil;
  EGL_SURFACE_TYPE = $3033;
  EGL_PBUFFER_BIT = $0001;
  EGL_RENDERABLE_TYPE = $3040;
  EGL_OPENGL_ES3_BIT = $0040;
  EGL_NONE = $3038;
  EGL_RED_SIZE = $3024;
  EGL_GREEN_SIZE = $3025;
  EGL_BLUE_SIZE = $3026;
  EGL_ALPHA_SIZE = $3028;
  EGL_CONTEXT_CLIENT_VERSION = $3098;
  EGL_WIDTH = $3057;
  EGL_HEIGHT = $3056;
  EGL_TRUE = 1;
{$ENDIF}

// --- Shader source: same logic, different version header ---
{$IFDEF MSWINDOWS}
const
  SHADER_HEADER =
    '#version 430 core'#10 +
    'layout(local_size_x = 256, local_size_y = 1, local_size_z = 1) in;'#10;
{$ELSE}
const
  SHADER_HEADER =
    '#version 310 es'#10 +
    'precision highp float;'#10 +
    'precision highp int;'#10 +
    'layout(local_size_x = 256, local_size_y = 1, local_size_z = 1) in;'#10;
{$ENDIF}

const
  SHADER_BODY =
    'struct DataRow {'#10 +
    '    int recNo;'#10 +
    '    int category;'#10 +
    '    float amount;'#10 +
    '    int reserved;'#10 +
    '    uvec4 textPack;'#10 +
    '};'#10 +
    'layout(std430, binding = 0) readonly buffer InputBuffer {'#10 +
    '    DataRow rows[];'#10 +
    '};'#10 +
    'layout(std430, binding = 1) writeonly buffer OutputBuffer {'#10 +
    '    int hitRecNos[];'#10 +
    '};'#10 +
    'layout(std430, binding = 2) coherent buffer CounterBuffer {'#10 +
    '    uint matchCount;'#10 +
    '    uint maxOut;'#10 +
    '};'#10 +
    'uniform int uRowCount;'#10 +
    'uniform int uTargetCategory;'#10 +
    'uniform float uMinAmount;'#10 +
    'uniform int uSearchLen;'#10 +
    'uniform uvec4 uSearchPack;'#10 +
    'uint getChar(uvec4 pack, int idx) {'#10 +
    '    uint word = pack[idx >> 2];'#10 +
    '    uint shift = uint((idx & 3) * 8);'#10 +
    '    return (word >> shift) & 0xFFu;'#10 +
    '}'#10 +
    'bool matchText(uvec4 rowPack) {'#10 +
    '    if (uSearchLen <= 0) return true;'#10 +
    '    if (uSearchLen > 16) return false;'#10 +
    '    int maxStart = 16 - uSearchLen;'#10 +
    '    for (int start = 0; start <= maxStart; ++start) {'#10 +
    '        bool ok = true;'#10 +
    '        for (int j = 0; j < uSearchLen; ++j) {'#10 +
    '            uint rc = getChar(rowPack, start + j);'#10 +
    '            if (rc == 0u || rc != getChar(uSearchPack, j)) {'#10 +
    '                ok = false;'#10 +
    '                break;'#10 +
    '            }'#10 +
    '        }'#10 +
    '        if (ok) return true;'#10 +
    '    }'#10 +
    '    return false;'#10 +
    '}'#10 +
    'void main() {'#10 +
    '    uint idx = gl_GlobalInvocationID.x;'#10 +
    '    if (idx >= uint(uRowCount)) return;'#10 +
    '    DataRow r = rows[idx];'#10 +
    '    if (uTargetCategory > 0 && r.category != uTargetCategory) return;'#10 +
    '    if (r.amount < uMinAmount) return;'#10 +
    '    if (!matchText(r.textPack)) return;'#10 +
    '    uint slot = atomicAdd(matchCount, 1u);'#10 +
    '    if (slot < maxOut) {'#10 +
    '        hitRecNos[slot] = r.recNo;'#10 +
    '    }'#10 +
    '}';

{$IFDEF MSWINDOWS}
type
  TwglCreateContextAttribsARB = function(hDC: HDC; hShareContext: HGLRC;
    const attribList: PInteger): HGLRC; stdcall;
{$ENDIF}

{ TDataSetGLESFilter }

constructor TDataSetGLESFilter.Create(AMaxResults: Integer);
begin
  inherited Create;
  FMaxResults := AMaxResults;
  InitHeadlessGL;
end;

destructor TDataSetGLESFilter.Destroy;
begin
  CleanupGL;
  inherited;
end;

{$IFDEF MSWINDOWS}
procedure TDataSetGLESFilter.InitHeadlessGL;
const
  CTX_ATTRIBS: array[0..6] of Integer = (
    WGL_CONTEXT_MAJOR_VERSION_ARB, 4,
    WGL_CONTEXT_MINOR_VERSION_ARB, 3,
    WGL_CONTEXT_PROFILE_MASK_ARB, WGL_CONTEXT_CORE_PROFILE_BIT_ARB, 0);
var
  PFD: TPixelFormatDescriptor;
  PF: Integer;
  TempRC: HGLRC;
  wglCreateContextAttribsARB: TwglCreateContextAttribsARB;
  Shader: GLuint;
  Src: string;
begin
  FDummyWnd := CreateWindowEx(0, 'STATIC', 'GLESFilter', WS_POPUP,
    0, 0, 1, 1, 0, 0, HInstance, nil);
  if FDummyWnd = 0 then raise Exception.Create('Failed to create dummy window.');
  FDC := GetDC(FDummyWnd);
  FillChar(PFD, SizeOf(PFD), 0);
  PFD.nSize := SizeOf(PFD); PFD.nVersion := 1;
  PFD.dwFlags := PFD_DRAW_TO_WINDOW or PFD_SUPPORT_OPENGL;
  PFD.iPixelType := PFD_TYPE_RGBA; PFD.cColorBits := 32;
  PF := ChoosePixelFormat(FDC, @PFD);
  SetPixelFormat(FDC, PF, @PFD);
  TempRC := wglCreateContext(FDC);
  wglMakeCurrent(FDC, TempRC);
  wglCreateContextAttribsARB := TwglCreateContextAttribsARB(
    wglGetProcAddress('wglCreateContextAttribsARB'));
  if Assigned(wglCreateContextAttribsARB) then
  begin
    FRC := wglCreateContextAttribsARB(FDC, 0, @CTX_ATTRIBS);
    if FRC <> 0 then
    begin
      wglMakeCurrent(0, 0); wglDeleteContext(TempRC);
      wglMakeCurrent(FDC, FRC);
    end else FRC := TempRC;
  end else FRC := TempRC;
  InitOpenGLext;
  if not Assigned(glDispatchCompute) or not Assigned(glBindBufferBase) then
    raise Exception.Create('OpenGL 4.3 Compute Shaders not supported.');
  Src := SHADER_HEADER + SHADER_BODY;
  Shader := CompileComputeShader(Src);
  FProgram := glCreateProgram();
  glAttachShader(FProgram, Shader);
  glLinkProgram(FProgram);
  glDeleteShader(Shader);
  FLocRowCount := glGetUniformLocation(FProgram, 'uRowCount');
  FLocCategory := glGetUniformLocation(FProgram, 'uTargetCategory');
  FLocMinAmount := glGetUniformLocation(FProgram, 'uMinAmount');
  FLocSearchLen := glGetUniformLocation(FProgram, 'uSearchLen');
  FLocSearchPack := glGetUniformLocation(FProgram, 'uSearchPack');
  glGenBuffers(1, @FInputSSBO);
  glGenBuffers(1, @FOutputSSBO);
  glGenBuffers(1, @FCounterSSBO);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FOutputSSBO);
  glBufferData(GL_SHADER_STORAGE_BUFFER, FMaxResults * SizeOf(Int32), nil, GL_DYNAMIC_COPY);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FCounterSSBO);
  glBufferData(GL_SHADER_STORAGE_BUFFER, 2 * SizeOf(UInt32), nil, GL_DYNAMIC_COPY);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
  FInitialized := True;
end;

procedure TDataSetGLESFilter.CleanupGL;
begin
  if FRC <> 0 then
  begin
    wglMakeCurrent(FDC, FRC);
    if FInputSSBO <> 0 then glDeleteBuffers(1, @FInputSSBO);
    if FOutputSSBO <> 0 then glDeleteBuffers(1, @FOutputSSBO);
    if FCounterSSBO <> 0 then glDeleteBuffers(1, @FCounterSSBO);
    if FProgram <> 0 then glDeleteProgram(FProgram);
    wglMakeCurrent(0, 0); wglDeleteContext(FRC); FRC := 0;
  end;
  if (FDC <> 0) and (FDummyWnd <> 0) then ReleaseDC(FDummyWnd, FDC);
  if FDummyWnd <> 0 then DestroyWindow(FDummyWnd);
  FInitialized := False;
end;
{$ELSE}
// ---------- Android / Linux (headless EGL + GLES 3.1) ----------
type
  TEGLDisplay = Pointer; TEGLSurface = Pointer; TEGLContext = Pointer;
  TEGLConfig = Pointer;
  TglDispatchCompute = procedure(nx, ny, nz: GLuint); cdecl;
  TglBindBufferBase = procedure(target, index, buffer: GLuint); cdecl;
  TglMemoryBarrier = procedure(barriers: GLbitfield); cdecl;
  TglGetBufferSubData = procedure(target: GLenum; offset, size: GLsizeiptr; data: Pointer); cdecl;
  TglMapBufferRange = function(target: GLenum; offset, length: GLsizeiptr; access: GLbitfield): Pointer; cdecl;
  TglUnmapBuffer = function(target: GLenum): GLboolean; cdecl;
  TglGenBuffers = procedure(n: GLsizei; buffers: PGLuint); cdecl;
  TglBindBuffer = procedure(target, buffer: GLuint); cdecl;
  TglBufferData = procedure(target: GLenum; size: GLsizeiptr; data: Pointer; usage: GLenum); cdecl;
  TglBufferSubData = procedure(target: GLenum; offset, size: GLsizeiptr; data: Pointer); cdecl;
  TglDeleteBuffers = procedure(n: GLsizei; buffers: PGLuint); cdecl;
  TglCreateShader = function(shaderType: GLenum): GLuint; cdecl;
  TglShaderSource = procedure(shader: GLuint; count: GLsizei; const str: PPAnsiChar; const length: PGLint); cdecl;
  TglCompileShader = procedure(shader: GLuint); cdecl;
  TglGetShaderiv = procedure(shader: GLuint; pname: GLenum; params: PGLint); cdecl;
  TglGetShaderInfoLog = procedure(shader: GLuint; bufSize: GLsizei; length: PGLsizei; infoLog: PAnsiChar); cdecl;
  TglDeleteShader = procedure(shader: GLuint); cdecl;
  TglCreateProgram = function: GLuint; cdecl;
  TglAttachShader = procedure(program_, shader: GLuint); cdecl;
  TglLinkProgram = procedure(program_: GLuint); cdecl;
  TglUseProgram = procedure(program_: GLuint); cdecl;
  TglDeleteProgram = procedure(program_: GLuint); cdecl;
  TglGetUniformLocation = function(program_: GLuint; const name: PAnsiChar): GLint; cdecl;
  TglUniform1i = procedure(location: GLint; v0: GLint); cdecl;
  TglUniform1f = procedure(location: GLint; v0: GLfloat); cdecl;
  TglUniform4ui = procedure(location: GLint; v0, v1, v2, v3: GLuint); cdecl;
  TglGetError = function: GLenum; cdecl;

var
  hEGL, hGLES: THandle;
  FnEglGetDisplay: function(native_display: Pointer): TEGLDisplay; cdecl;
  FnEglInitialize: function(dpy: TEGLDisplay; major, minor: PGLint): Boolean; cdecl;
  FnEglChooseConfig: function(dpy: TEGLDisplay; attrib_list: PGLint; configs: PPointer;
    config_size: Integer; num_config: PGLint): Boolean; cdecl;
  FnEglCreatePbufferSurface: function(dpy: TEGLDisplay; config: TEGLConfig;
    attrib_list: PGLint): TEGLSurface; cdecl;
  FnEglCreateContext: function(dpy: TEGLDisplay; config: TEGLConfig;
    share_context: TEGLContext; attrib_list: PGLint): TEGLContext; cdecl;
  FnEglMakeCurrent: function(dpy: TEGLDisplay; draw, read: TEGLSurface;
    ctx: TEGLContext): Boolean; cdecl;
  FnEglGetProcAddress: function(const procname: PAnsiChar): Pointer; cdecl;
  FnEglDestroyContext: function(dpy: TEGLDisplay; ctx: TEGLContext): Boolean; cdecl;
  FnEglDestroySurface: function(dpy: TEGLDisplay; surf: TEGLSurface): Boolean; cdecl;
  FnEglTerminate: function(dpy: TEGLDisplay): Boolean; cdecl;

  glDispatchCompute: TglDispatchCompute;
  glBindBufferBase: TglBindBufferBase;
  glMemoryBarrier: TglMemoryBarrier;
  glGetBufferSubData: TglGetBufferSubData;
  glMapBufferRange: TglMapBufferRange;
  glUnmapBuffer: TglUnmapBuffer;
  glGenBuffers: TglGenBuffers;
  glBindBuffer: TglBindBuffer;
  glBufferData: TglBufferData;
  glBufferSubData: TglBufferSubData;
  glDeleteBuffers: TglDeleteBuffers;
  glCreateShader: TglCreateShader;
  glShaderSource: TglShaderSource;
  glCompileShader: TglCompileShader;
  glGetShaderiv: TglGetShaderiv;
  glGetShaderInfoLog: TglGetShaderInfoLog;
  glDeleteShader: TglDeleteShader;
  glCreateProgram: TglCreateProgram;
  glAttachShader: TglAttachShader;
  glLinkProgram: TglLinkProgram;
  glUseProgram: TglUseProgram;
  glDeleteProgram: TglDeleteProgram;
  glGetUniformLocation: TglGetUniformLocation;
  glUniform1i: TglUniform1i;
  glUniform1f: TglUniform1f;
  glUniform4ui: TglUniform4ui;

function LoadProc(const AName: string): Pointer;
begin
  Result := nil;
  if Assigned(FnEglGetProcAddress) then
    Result := FnEglGetProcAddress(PAnsiChar(AnsiString(AName)));
  if not Assigned(Result) and (hGLES <> 0) then
    Result := dlsym(hGLES, PAnsiChar(AnsiString(AName)));  
end;

procedure LoadGLESFunctions;
begin
  @glDispatchCompute := LoadProc('glDispatchCompute');
  @glBindBufferBase := LoadProc('glBindBufferBase');
  @glMemoryBarrier := LoadProc('glMemoryBarrier');
  @glGetBufferSubData := LoadProc('glGetBufferSubData');
  @glMapBufferRange := LoadProc('glMapBufferRange');
  @glUnmapBuffer := LoadProc('glUnmapBuffer');
  @glGenBuffers := LoadProc('glGenBuffers');
  @glBindBuffer := LoadProc('glBindBuffer');
  @glBufferData := LoadProc('glBufferData');
  @glBufferSubData := LoadProc('glBufferSubData');
  @glDeleteBuffers := LoadProc('glDeleteBuffers');
  @glCreateShader := LoadProc('glCreateShader');
  @glShaderSource := LoadProc('glShaderSource');
  @glCompileShader := LoadProc('glCompileShader');
  @glGetShaderiv := LoadProc('glGetShaderiv');
  @glGetShaderInfoLog := LoadProc('glGetShaderInfoLog');
  @glDeleteShader := LoadProc('glDeleteShader');
  @glCreateProgram := LoadProc('glCreateProgram');
  @glAttachShader := LoadProc('glAttachShader');
  @glLinkProgram := LoadProc('glLinkProgram');
  @glUseProgram := LoadProc('glUseProgram');
  @glDeleteProgram := LoadProc('glDeleteProgram');
  @glGetUniformLocation := LoadProc('glGetUniformLocation');
  @glUniform1i := LoadProc('glUniform1i');
  @glUniform1f := LoadProc('glUniform1f');
  @glUniform4ui := LoadProc('glUniform4ui');
end;

procedure TDataSetGLESFilter.InitHeadlessGL;
var
  CfgAttribs: array[0..12] of GLint;
  CtxAttribs: array[0..2] of GLint;
  PbufAttribs: array[0..4] of GLint;
  Cfg: TEGLConfig; NumCfg: GLint; Major, Minor: GLint;
  Shader: GLuint; Src: string;
begin
  hEGL := dlopen('libEGL.so', RTLD_NOW or RTLD_GLOBAL);
  if hEGL = 0 then hEGL := dlopen('libEGL.so.1', RTLD_NOW or RTLD_GLOBAL);
  if hEGL = 0 then hEGL := dlopen('libEGL.so.1.0.0', RTLD_NOW or RTLD_GLOBAL);
  hGLES := dlopen('libGLESv2.so', RTLD_NOW or RTLD_GLOBAL);
  if hGLES = 0 then hGLES := dlopen('libGLESv2.so.2', RTLD_NOW or RTLD_GLOBAL);
  if (hEGL = 0) or (hGLES = 0) then
    raise Exception.Create('Failed to load libEGL / libGLESv2.');

  @FnEglGetDisplay := dlsym(hEGL, 'eglGetDisplay');
  @FnEglInitialize := dlsym(hEGL, 'eglInitialize');
  @FnEglChooseConfig := dlsym(hEGL, 'eglChooseConfig');
  @FnEglCreatePbufferSurface := dlsym(hEGL, 'eglCreatePbufferSurface');
  @FnEglCreateContext := dlsym(hEGL, 'eglCreateContext');
  @FnEglMakeCurrent := dlsym(hEGL, 'eglMakeCurrent');
  @FnEglGetProcAddress := dlsym(hEGL, 'eglGetProcAddress');
  @FnEglDestroyContext := dlsym(hEGL, 'eglDestroyContext');
  @FnEglDestroySurface := dlsym(hEGL, 'eglDestroySurface');
  @FnEglTerminate := dlsym(hEGL, 'eglTerminate');

  if not Assigned(FnEglGetDisplay) then
    raise Exception.Create('eglGetDisplay missing.');

  LoadGLESFunctions;

  FEGLDisplay := FnEglGetDisplay(EGL_DEFAULT_DISPLAY);
  if FEGLDisplay = nil then raise Exception.Create('eglGetDisplay failed.');
  if not FnEglInitialize(FEGLDisplay, @Major, @Minor) then
    raise Exception.Create('eglInitialize failed.');

  CfgAttribs[0] := EGL_SURFACE_TYPE;  CfgAttribs[1] := EGL_PBUFFER_BIT;
  CfgAttribs[2] := EGL_RENDERABLE_TYPE; CfgAttribs[3] := EGL_OPENGL_ES3_BIT;
  CfgAttribs[4] := EGL_RED_SIZE;  CfgAttribs[5] := 8;
  CfgAttribs[6] := EGL_GREEN_SIZE; CfgAttribs[7] := 8;
  CfgAttribs[8] := EGL_BLUE_SIZE; CfgAttribs[9] := 8;
  CfgAttribs[10] := EGL_ALPHA_SIZE; CfgAttribs[11] := 8;
  CfgAttribs[12] := EGL_NONE;

  if not FnEglChooseConfig(FEGLDisplay, @CfgAttribs[0], @Cfg, 1, @NumCfg) or (NumCfg < 1) then
    raise Exception.Create('eglChooseConfig failed.');

  PbufAttribs[0] := EGL_WIDTH; PbufAttribs[1] := 1;
  PbufAttribs[2] := EGL_HEIGHT; PbufAttribs[3] := 1;
  PbufAttribs[4] := EGL_NONE;
  FEGLSurface := FnEglCreatePbufferSurface(FEGLDisplay, Cfg, @PbufAttribs[0]);
  if FEGLSurface = nil then raise Exception.Create('eglCreatePbufferSurface failed.');

  CtxAttribs[0] := EGL_CONTEXT_CLIENT_VERSION; CtxAttribs[1] := 3;
  CtxAttribs[2] := EGL_NONE;
  FEGLContext := FnEglCreateContext(FEGLDisplay, Cfg, EGL_NO_CONTEXT, @CtxAttribs[0]);
  if FEGLContext = nil then raise Exception.Create('eglCreateContext failed.');

  if not FnEglMakeCurrent(FEGLDisplay, FEGLSurface, FEGLSurface, FEGLContext) then
    raise Exception.Create('eglMakeCurrent failed.');

  if not Assigned(glDispatchCompute) then
    raise Exception.Create('GLES 3.1 compute shaders not supported.');

  Src := SHADER_HEADER + SHADER_BODY;
  Shader := CompileComputeShader(Src);
  FProgram := glCreateProgram();
  glAttachShader(FProgram, Shader);
  glLinkProgram(FProgram);
  glDeleteShader(Shader);
  FLocRowCount := glGetUniformLocation(FProgram, 'uRowCount');
  FLocCategory := glGetUniformLocation(FProgram, 'uTargetCategory');
  FLocMinAmount := glGetUniformLocation(FProgram, 'uMinAmount');
  FLocSearchLen := glGetUniformLocation(FProgram, 'uSearchLen');
  FLocSearchPack := glGetUniformLocation(FProgram, 'uSearchPack');
  glGenBuffers(1, @FInputSSBO);
  glGenBuffers(1, @FOutputSSBO);
  glGenBuffers(1, @FCounterSSBO);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FOutputSSBO);
  glBufferData(GL_SHADER_STORAGE_BUFFER, FMaxResults * SizeOf(Int32), nil, GL_DYNAMIC_COPY);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FCounterSSBO);
  glBufferData(GL_SHADER_STORAGE_BUFFER, 2 * SizeOf(UInt32), nil, GL_DYNAMIC_COPY);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
  FInitialized := True;
end;

procedure TDataSetGLESFilter.CleanupGL;
begin
  if FEGLContext <> nil then
  begin
    // delete GL objects while the context is STILL current:
    if FInputSSBO   <> 0 then glDeleteBuffers(1, @FInputSSBO);
    if FOutputSSBO  <> 0 then glDeleteBuffers(1, @FOutputSSBO);
    if FCounterSSBO <> 0 then glDeleteBuffers(1, @FCounterSSBO);
    if FProgram     <> 0 then glDeleteProgram(FProgram);
    FInputSSBO := 0; FOutputSSBO := 0; FCounterSSBO := 0; FProgram := 0;

    // Now safe to detach + destroy the context:
    FnEglMakeCurrent(FEGLDisplay, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    FnEglDestroyContext(FEGLDisplay, FEGLContext);
    FnEglDestroySurface(FEGLDisplay, FEGLSurface);
    FnEglTerminate(FEGLDisplay);
    FEGLContext := nil; FEGLSurface := nil; FEGLDisplay := nil;
  end;
  if hEGL  <> 0 then dlclose(hEGL);
  if hGLES <> 0 then dlclose(hGLES);
  hEGL := 0; hGLES := 0;
  FInitialized := False;
end;

{$ENDIF}

{$IFDEF MSWINDOWS}
function TDataSetGLESFilter.CompileComputeShader(const ASource: string): GLuint;
var
  SrcAnsi: UTF8String; PSrc: PGLchar;
  Status, LogLen: GLint; LogBuf: TBytes;
begin
  Result := glCreateShader(GL_COMPUTE_SHADER);
  SrcAnsi := UTF8String(ASource);
  PSrc := PGLchar(SrcAnsi);
  glShaderSource(Result, 1, @PSrc, nil);
  glCompileShader(Result);
  glGetShaderiv(Result, GL_COMPILE_STATUS, @Status);
  if Status = 0 then
  begin
    glGetShaderiv(Result, GL_INFO_LOG_LENGTH, @LogLen);
    SetLength(LogBuf, LogLen);
    glGetShaderInfoLog(Result, LogLen, nil, Pointer(LogBuf));
    glDeleteShader(Result);
    raise Exception.Create('Shader compile error: ' + TEncoding.UTF8.GetString(LogBuf));
  end;
end;
{$ELSE}
function TDataSetGLESFilter.CompileComputeShader(const ASource: string): GLuint;
var
  SrcAnsi: UTF8String; PSrc: PAnsiChar;
  Status, LogLen: GLint; LogBuf: TBytes;
begin
  Result := glCreateShader(GL_COMPUTE_SHADER);
  SrcAnsi := UTF8String(ASource);
  PSrc := PAnsiChar(SrcAnsi);
  glShaderSource(Result, 1, @PSrc, nil);
  glCompileShader(Result);
  glGetShaderiv(Result, GL_COMPILE_STATUS, @Status);
  if Status = 0 then
  begin
    glGetShaderiv(Result, GL_INFO_LOG_LENGTH, @LogLen);
    SetLength(LogBuf, LogLen);
    glGetShaderInfoLog(Result, LogLen, nil, PAnsiChar(LogBuf));
    glDeleteShader(Result);
    raise Exception.Create('Shader compile error: ' + TEncoding.UTF8.GetString(LogBuf));
  end;
end;
{$ENDIF}

class procedure TDataSetGLESFilter.PackText16(const AText: string;
  out P0, P1, P2, P3: UInt32);
var
  Upper: string; I, Len, WordIdx, Shift: Integer; Ch: Byte;
begin
  P0 := 0; P1 := 0; P2 := 0; P3 := 0;
  Upper := UpperCase(Trim(AText));
  Len := Length(Upper);
  if Len > 16 then Len := 16;
  for I := 1 to Len do
  begin
    if Ord(Upper[I]) <= 255 then Ch := Byte(Ord(Upper[I])) else Ch := Ord('?');
    WordIdx := (I - 1) shr 2;
    Shift := ((I - 1) and 3) * 8;
    case WordIdx of
      0: P0 := P0 or (UInt32(Ch) shl Shift);
      1: P1 := P1 or (UInt32(Ch) shl Shift);
      2: P2 := P2 or (UInt32(Ch) shl Shift);
      3: P3 := P3 or (UInt32(Ch) shl Shift);
    end;
  end;
end;

procedure TDataSetGLESFilter.Attach(ADataSet: TDataSet;
  const ACatField, AAmountField, ATextField: string);
var
  Rows: array of TGPUDataRow;
  FldCat, FldAmount, FldText: TField;
  Idx: Integer; Bm: TBookmark;
begin
  if not FInitialized then Exit;
  ADataSet.DisableControls;
  Bm := ADataSet.GetBookmark;
  try
    FRowCount := ADataSet.RecordCount;
    SetLength(Rows, FRowCount);
    FldCat := ADataSet.FieldByName(ACatField);
    FldAmount := ADataSet.FieldByName(AAmountField);
    FldText := ADataSet.FieldByName(ATextField);
    Idx := 0;
    ADataSet.First;
    while not ADataSet.Eof do
    begin
      if Idx >= Length(Rows) then SetLength(Rows, Length(Rows) + 65536);
      Rows[Idx].RecNo := Idx + 1;
      Rows[Idx].Category := FldCat.AsInteger;
      Rows[Idx].Amount := FldAmount.AsFloat;
      Rows[Idx].Reserved := 0;
      PackText16(FldText.AsString,
        Rows[Idx].TextPack0, Rows[Idx].TextPack1,
        Rows[Idx].TextPack2, Rows[Idx].TextPack3);
      Inc(Idx); ADataSet.Next;
    end;
    FRowCount := Idx;
    glBindBuffer(GL_SHADER_STORAGE_BUFFER, FInputSSBO);
    if FRowCount > 0 then
      glBufferData(GL_SHADER_STORAGE_BUFFER, FRowCount * SizeOf(TGPUDataRow),
        Pointer(Rows), GL_STATIC_DRAW)
    else
      glBufferData(GL_SHADER_STORAGE_BUFFER, 32, nil, GL_STATIC_DRAW);
    glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
  finally
    if ADataSet.BookmarkValid(Bm) then ADataSet.GotoBookmark(Bm);
    ADataSet.FreeBookmark(Bm);
    ADataSet.EnableControls;
  end;
end;

procedure TDataSetGLESFilter.ReadCounter(out ACount: UInt32);
{$IFDEF MSWINDOWS}
begin
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FCounterSSBO);
  glGetBufferSubData(GL_SHADER_STORAGE_BUFFER, 0, SizeOf(UInt32), @ACount);
end;
{$ELSE}
var P: Pointer;
begin
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FCounterSSBO);
  P := glMapBufferRange(GL_SHADER_STORAGE_BUFFER, 0, SizeOf(UInt32), GL_MAP_READ_BIT);
  if P <> nil then
  begin
    ACount := PUInt32(P)^;
    glUnmapBuffer(GL_SHADER_STORAGE_BUFFER);
  end else ACount := 0;
end;
{$ENDIF}

function TDataSetGLESFilter.Filter(const ASearchText: string; ACategory: Integer;
  AMinAmount: Single; out ATotalMatches: Integer): TArray<Integer>;
var
  CountVal, MaxVal: UInt32;
  SP0, SP1, SP2, SP3: UInt32;
  CleanSearch: string;
  SearchLen, Groups, CopyCount: Integer;
{$IFNDEF MSWINDOWS}
  P: Pointer;
{$ENDIF}
begin
  ATotalMatches := 0; Result := nil;
  if (not FInitialized) or (FRowCount <= 0) then Exit;
  CountVal := 0; MaxVal := UInt32(FMaxResults);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FCounterSSBO);
  glBufferSubData(GL_SHADER_STORAGE_BUFFER, 0, SizeOf(UInt32), @CountVal);
  glBufferSubData(GL_SHADER_STORAGE_BUFFER, SizeOf(UInt32), SizeOf(UInt32), @MaxVal);
  glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 0, FInputSSBO);
  glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 1, FOutputSSBO);
  glBindBufferBase(GL_SHADER_STORAGE_BUFFER, 2, FCounterSSBO);
  CleanSearch := UpperCase(Trim(ASearchText));
  SearchLen := Length(CleanSearch);
  if SearchLen > 16 then SearchLen := 16;
  PackText16(CleanSearch, SP0, SP1, SP2, SP3);
  glUseProgram(FProgram);
  glUniform1i(FLocRowCount, FRowCount);
  glUniform1i(FLocCategory, ACategory);
  glUniform1f(FLocMinAmount, AMinAmount);
  glUniform1i(FLocSearchLen, SearchLen);
  glUniform4ui(FLocSearchPack, SP0, SP1, SP2, SP3);
  Groups := (FRowCount + 255) div 256;
  glDispatchCompute(Groups, 1, 1);
  glMemoryBarrier(GL_SHADER_STORAGE_BARRIER_BIT);
  ReadCounter(CountVal);
  ATotalMatches := Integer(CountVal);
  CopyCount := ATotalMatches;
  if CopyCount > FMaxResults then CopyCount := FMaxResults;
  if CopyCount > 0 then
  begin
    SetLength(Result, CopyCount);
    glBindBuffer(GL_SHADER_STORAGE_BUFFER, FOutputSSBO);
    {$IFDEF MSWINDOWS}
    glGetBufferSubData(GL_SHADER_STORAGE_BUFFER, 0,
      CopyCount * SizeOf(Int32), Pointer(Result));
    {$ELSE}
    P := glMapBufferRange(GL_SHADER_STORAGE_BUFFER, 0,
      CopyCount * SizeOf(Int32), GL_MAP_READ_BIT);
    if P <> nil then
    begin
      Move(P^, Pointer(Result)^, CopyCount * SizeOf(Int32));
      glUnmapBuffer(GL_SHADER_STORAGE_BUFFER);
    end;
    {$ENDIF}
  end;
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
  glUseProgram(0);
end;

end.