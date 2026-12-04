unit uDataSetMetalFilter;

{*******************************************************************************
  uDataSetMetalFilter.pas v0.2
  Apple Metal Compute kernel filter for TDataSet (macOS / iOS).
  Public API mirrors uDataSetGLESFilter 1:1 so the caller can switch backends
  with a single IFDEF. Zero VCL/FMX dependencies.
  Author:  Lara Miriam Tamy Reschke / LaMitaOne
*******************************************************************************}

interface

uses
  System.SysUtils, System.Classes, Data.DB
  {$IFDEF MACOS}
    , Macapi.ObjectiveC, Macapi.Helpers, Macapi.Metal
  {$ENDIF};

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

  TDataSetMetalFilter = class
  private
    FInitialized: Boolean;
    FMaxResults, FRowCount: Integer;


    {$IFDEF MACOS}


    FDevice: MTLDevice;
    FLibrary: MTLLibrary;
    FFunction: MTLFunction;
    FPipeline: MTLComputePipelineState;
    FQueue: MTLCommandQueue;
    FInputBuf, FOutputBuf, FCounterBuf: MTLBuffer;
    procedure InitMetal;
    procedure CleanupMetal;
    procedure ReadCounter(out ACount: UInt32);
    {$ENDIF}
    class procedure PackText16(const AText: string; out P0, P1, P2, P3: UInt32); static;
  public
    constructor Create(AMaxResults: Integer = 50000);
    destructor Destroy; override;
    procedure Attach(ADataSet: TDataSet; const ACatField, AAmountField, ATextField: string);
    function Filter(const ASearchText: string; ACategory: Integer; AMinAmount: Single; out ATotalMatches: Integer): TArray<Integer>;
    property IsReady: Boolean read FInitialized;
    property RowCount: Integer read FRowCount;
    property MaxResults: Integer read FMaxResults;
  end;

implementation

{$IFDEF MACOS}

uses
  {$IFDEF IOS}
  iOSapi.CocoaTypes, iOSapi.Foundation;
  {$ELSE}
  Macapi.CocoaTypes, Macapi.Foundation;
  {$ENDIF}

const
  MTLResourceStorageModeShared = 0;
  THREADS_PER_GROUP = 256;
  MSL_SOURCE: string = '#include <metal_stdlib>'#10 + 'using namespace metal;'#10 + 'struct DataRow {'#10 + '    int32_t recNo;'#10 + '    int32_t category;'#10 + '    float   amount;'#10 + '    int32_t reserved;'#10 + '    uint32_t textPack[4];'#10 + '};'#10 + 'struct FilterParams {'#10 + '    int32_t  rowCount;'#10 + '    int32_t  targetCategory;'#10 + '    float    minAmount;'#10 + '    int32_t  searchLen;'#10 + '    uint32_t searchPack[4];'#10 + '};'#10 +
    'kernel void datasetFilterKernel(const device DataRow* rows       [[buffer(0)]],'#10 + '                                device int32_t* hitRecNos          [[buffer(1)]],'#10 + '                                device atomic_uint* counters       [[buffer(2)]],'#10 + '                                constant FilterParams& params      [[buffer(3)]],'#10 + '                                uint2 tid [[thread_position_in_grid]]) {'#10 + '    if (tid.x >= (uint)params.rowCount) return;'#10 +
    '    DataRow r = rows[tid.x];'#10 + '    if (params.targetCategory > 0 && r.category != params.targetCategory) return;'#10 + '    if (r.amount < params.minAmount) return;'#10 + '    if (params.searchLen > 0) {'#10 + '        if (params.searchLen > 16) return;'#10 + '        bool matched = false;'#10 + '        int maxStart = 16 - params.searchLen;'#10 + '        for (int start = 0; start <= maxStart; ++start) {'#10 + '            bool ok = true;'#10 +
    '            for (int j = 0; j < params.searchLen; ++j) {'#10 + '                uint rc = r.textPack[(start + j) >> 2] >> (((start + j) & 3) * 8) & 0xFFu;'#10 + '                uint sc = params.searchPack[j >> 2] >> ((j & 3) * 8) & 0xFFu;'#10 + '                if (rc == 0u || rc != sc) { ok = false; break; }'#10 + '            }'#10 + '            if (ok) { matched = true; break; }'#10 + '        }'#10 + '        if (!matched) return;'#10 + '    }'#10 + '    uint slot = atomic_fetch_add_explicit(&counters[0], 1u, memory_order_relaxed);'#10 + '    if (slot < atomic_load_explicit(&counters[1], memory_order_relaxed)) {'#10 + '        hitRecNos[slot] = r.recNo;'#10 + '    }'#10 + '}';
{$ENDIF}

{ TDataSetMetalFilter }

constructor TDataSetMetalFilter.Create(AMaxResults: Integer);
begin
  inherited Create;
  FMaxResults := AMaxResults;
  {$IFDEF MACOS}
  InitMetal;
  {$ENDIF}
end;

destructor TDataSetMetalFilter.Destroy;
begin
  {$IFDEF MACOS}
  CleanupMetal;
  {$ENDIF}
  inherited;
end;

{$IFDEF MACOS}
procedure TDataSetMetalFilter.InitMetal;
var
  Err, DevPtr: Pointer;
begin
  Err := nil;
  DevPtr := MTLCreateSystemDefaultDevice();
  if DevPtr = nil then
    raise Exception.Create('No Metal-capable GPU found (MTLCreateSystemDefaultDevice failed).');
  FDevice := TMTLDevice.Wrap(DevPtr);
  FQueue := FDevice.newCommandQueue();
  if FQueue = nil then
    raise Exception.Create('newCommandQueue failed.');
  FLibrary := FDevice.newLibraryWithSourceOptionsError(StrToNSStr(MSL_SOURCE), nil, @Err);
  if (FLibrary = nil) or (Err <> nil) then
  begin
    if Err <> nil then
      raise Exception.Create('newLibraryWithSource error: ' + NSStrToStr(TNSError.Wrap(Err).localizedDescription))
    else
      raise Exception.Create('newLibraryWithSource failed.');
  end;
  FFunction := FLibrary.newFunctionWithName(StrToNSStr('datasetFilterKernel'));
  if FFunction = nil then
    raise Exception.Create('Kernel function "datasetFilterKernel" not found in library.');
  FPipeline := FDevice.newComputePipelineStateWithFunctionError(FFunction, @Err);
  if (FPipeline = nil) or (Err <> nil) then
  begin
    if Err <> nil then
      raise Exception.Create('newComputePipelineState error: ' + NSStrToStr(TNSError.Wrap(Err).localizedDescription))
    else
      raise Exception.Create('newComputePipelineState failed.');
  end;
  FOutputBuf := FDevice.newBufferWithLength(FMaxResults * SizeOf(Int32), MTLResourceStorageModeShared);
  FCounterBuf := FDevice.newBufferWithLength(2 * SizeOf(UInt32), MTLResourceStorageModeShared);
  if (FOutputBuf = nil) or (FCounterBuf = nil) then
    raise Exception.Create('newBufferWithLength failed.');
  FInitialized := True;
end;

procedure TDataSetMetalFilter.CleanupMetal;
begin
  FOutputBuf := nil;
  FCounterBuf := nil;
  FInputBuf := nil;
  FPipeline := nil;
  FFunction := nil;
  FLibrary := nil;
  FQueue := nil;
  FDevice := nil;
  FInitialized := False;
end;
{$ENDIF}

class procedure TDataSetMetalFilter.PackText16(const AText: string; out P0, P1, P2, P3: UInt32);
var
  Upper: string;
  I, Len, WordIdx, Shift: Integer;
  Ch: Byte;
begin
  P0 := 0;
  P1 := 0;
  P2 := 0;
  P3 := 0;
  Upper := UpperCase(Trim(AText));
  Len := Length(Upper);
  if Len > 16 then
    Len := 16;
  for I := 1 to Len do
  begin
    if Ord(Upper[I]) <= 255 then
      Ch := Byte(Ord(Upper[I]))
    else
      Ch := Ord('?');
    WordIdx := (I - 1) shr 2;
    Shift := ((I - 1) and 3) * 8;
    case WordIdx of
      0:
        P0 := P0 or (UInt32(Ch) shl Shift);
      1:
        P1 := P1 or (UInt32(Ch) shl Shift);
      2:
        P2 := P2 or (UInt32(Ch) shl Shift);
      3:
        P3 := P3 or (UInt32(Ch) shl Shift);
    end;
  end;
end;

{$IFDEF MACOS}
procedure TDataSetMetalFilter.Attach(ADataSet: TDataSet; const ACatField, AAmountField, ATextField: string);
var
  Rows: array of TGPUDataRow;
  FldCat, FldAmount, FldText: TField;
  Idx: Integer;
  Bm: TBookmark;
  ByteSize: NSUInteger;
begin
  if not FInitialized then
    Exit;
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
      if Idx >= Length(Rows) then
        SetLength(Rows, Length(Rows) + 65536);
      Rows[Idx].RecNo := Idx + 1;
      Rows[Idx].Category := FldCat.AsInteger;
      Rows[Idx].Amount := FldAmount.AsFloat;
      Rows[Idx].Reserved := 0;
      PackText16(FldText.AsString, Rows[Idx].TextPack0, Rows[Idx].TextPack1, Rows[Idx].TextPack2, Rows[Idx].TextPack3);
      Inc(Idx);
      ADataSet.Next;
    end;
    FRowCount := Idx;
    FInputBuf := nil;
    if FRowCount > 0 then
    begin
      ByteSize := NSUInteger(FRowCount) * SizeOf(TGPUDataRow);
      FInputBuf := FDevice.newBufferWithLength(ByteSize, MTLResourceStorageModeShared);
      if FInputBuf = nil then
        raise Exception.Create('newBufferWithLength failed for input rows.');
      Move(Pointer(Rows)^, FInputBuf.contents^, ByteSize);
    end
    else
      FInputBuf := FDevice.newBufferWithLength(SizeOf(TGPUDataRow), MTLResourceStorageModeShared);
  finally
    if ADataSet.BookmarkValid(Bm) then
      ADataSet.GotoBookmark(Bm);
    ADataSet.FreeBookmark(Bm);
    ADataSet.EnableControls;
  end;
end;
{$ELSE}

procedure TDataSetMetalFilter.Attach(ADataSet: TDataSet; const ACatField, AAmountField, ATextField: string);
begin
  FRowCount := ADataSet.RecordCount;
end;
{$ENDIF}

{$IFDEF MACOS}

procedure TDataSetMetalFilter.ReadCounter(out ACount: UInt32);
begin
  ACount := PCardinal(FCounterBuf.contents)^;
end;

function TDataSetMetalFilter.Filter(const ASearchText: string; ACategory: Integer; AMinAmount: Single; out ATotalMatches: Integer): TArray<Integer>;
type
  TFilterParams = packed record
    RowCount: Int32;
    TargetCategory: Int32;
    MinAmount: Single;
    SearchLen: Int32;
    SearchPack: array[0..3] of UInt32;
  end;
var
  Params: TFilterParams;
  CountVal, MaxVal: UInt32;
  SP0, SP1, SP2, SP3: UInt32;
  CleanSearch: string;
  SearchLen, CopyCount: Integer;
  Cmd: MTLCommandBuffer;
  Enc: MTLComputeCommandEncoder;
  GridSize, GroupSize: MTLSize;
  HitsPtr: PInteger;
begin
  ATotalMatches := 0;
  Result := nil;
  if (not FInitialized) or (FRowCount <= 0) then
    Exit;

  CountVal := 0;
  MaxVal := UInt32(FMaxResults);

  PCardinal(FCounterBuf.contents)^ := CountVal;
  PCardinal(NativeUInt(FCounterBuf.contents) + SizeOf(UInt32))^ := MaxVal;
  CleanSearch := UpperCase(Trim(ASearchText));
  SearchLen := Length(CleanSearch);
  if SearchLen > 16 then
    SearchLen := 16;
  PackText16(CleanSearch, SP0, SP1, SP2, SP3);
  Params.RowCount := FRowCount;
  Params.TargetCategory := ACategory;
  Params.MinAmount := AMinAmount;
  Params.SearchLen := SearchLen;
  Params.SearchPack[0] := SP0;
  Params.SearchPack[1] := SP1;
  Params.SearchPack[2] := SP2;
  Params.SearchPack[3] := SP3;
  Cmd := FQueue.commandBuffer();
  Enc := Cmd.computeCommandEncoder();
  Enc.setComputePipelineState(FPipeline);
  Enc.setBuffer(FInputBuf, 0, 0);
  Enc.setBuffer(FOutputBuf, 0, 1);
  Enc.setBuffer(FCounterBuf, 0, 2);
  Enc.setBytes(@Params, SizeOf(Params), 3);
  GridSize.width := NSUInteger((FRowCount + THREADS_PER_GROUP - 1) div THREADS_PER_GROUP);
  GridSize.height := 1;
  GridSize.depth := 1;
  GroupSize.width := THREADS_PER_GROUP;
  GroupSize.height := 1;
  GroupSize.depth := 1;
  Enc.dispatchThreadgroups(GridSize, GroupSize);
  Enc.endEncoding();
  Cmd.commit();
  Cmd.waitUntilCompleted();
  ReadCounter(CountVal);
  ATotalMatches := Integer(CountVal);
  CopyCount := ATotalMatches;
  if CopyCount > FMaxResults then
    CopyCount := FMaxResults;
  if CopyCount > 0 then
  begin
    SetLength(Result, CopyCount);
    HitsPtr := PInteger(FOutputBuf.contents);
    Move(HitsPtr^, Pointer(Result)^, CopyCount * SizeOf(Int32));
  end;
end;
{$ELSE}

function TDataSetMetalFilter.Filter(const ASearchText: string; ACategory: Integer; AMinAmount: Single; out ATotalMatches: Integer): TArray<Integer>;
begin
  ATotalMatches := 0;
  Result := nil;
end;
{$ENDIF}

end.

