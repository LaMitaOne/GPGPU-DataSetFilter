{*******************************************************************************
  Unit1.pas
  FireMonkey demo application for uDataSetGPUFilter (OpenGL 4.3 Compute Shader)

  Populates an in-memory TFDMemTable with 1,000,000 rows, uploads the indexed
  columns to GPU VRAM, and compares real-time GPU filtering against a classic
  single-threaded CPU dataset scan.

  FMX TStringGrid shows the first 2,000 matching rows (0-based Rows).
*******************************************************************************}
unit Unit1;

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.Diagnostics, System.StrUtils,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Controls.Presentation, FMX.Edit, FMX.ListBox, FMX.SpinBox,
  FMX.Grid.Style, FMX.Grid, FMX.ScrollBox,
  Data.DB, FireDAC.Stan.Intf, FireDAC.Stan.Option, FireDAC.Stan.Param,
  FireDAC.Stan.Error, FireDAC.DatS, FireDAC.Phys.Intf, FireDAC.DApt.Intf,
  FireDAC.Comp.DataSet, FireDAC.Comp.Client,
  uDataSetMetalFilter, FMX.Memo.Types, FMX.Memo;

type
  TForm1 = class(TForm)
    Panel1: TPanel;
    memoLog: TMemo;
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure FormShow(Sender: TObject);
  private
    FpnlTop: TPanel;
    FedtSearch: TEdit;
    FcmbCategory: TComboBox;
    FspnMinAmount: TSpinBox;
    FbtnBenchmarkCPU: TButton;
    FlblStats: TLabel;
    FStringGrid: TStringGrid;

    FMemTable: TFDMemTable;
    FGPUFilter: TDataSetMetalFilter;
    FHitMask: array of Byte;
    FUseFilterMask: Boolean;

    procedure BuildUI;
    procedure GenerateSampleData(ARowCount: Integer);
    procedure FilterChanged(Sender: TObject);
    procedure BenchmarkCPUClick(Sender: TObject);
    procedure MemTableFilterRecord(DataSet: TDataSet; var Accept: Boolean);
    procedure RunGPUFilter;
    procedure PopulateGrid(const Hits: TIntegerDynArray; TotalMatches: Integer);
  public
  end;

var
  Form1: TForm1;

implementation

{$R *.fmx}

const
  ROW_COUNT = 1000000; // 1 million sample records
  MAX_GRID_ROWS = 2000;

  BRANDS: array[0..9] of string = (
    'YUTANI', 'ULTRA', 'NANO', 'HYPER', 'CYBER',
    'QUANTUM', 'TURBO', 'MEGA', 'CORE', 'PRIME'
  );
  ITEMS: array[0..9] of string = (
    'SENSOR', 'MODULE', 'SERVER', 'DISPLAY', 'BATTERY',
    'ENGINE', 'SCANNER', 'ROUTER', 'VALVE', 'DRIVE'
  );
  MODELS: array[0..9] of string = (
    'MK-IV', 'X200', 'V3', 'LITE', 'MAX',
    'PRO', 'PLUS', 'ALPHA', 'EDITION', 'HD'
  );

procedure TForm1.BuildUI;
var
  lbl1, lbl2, lbl3: TLabel;
  Col: TStringColumn;
  I: Integer;
begin
  Caption := 'Delphi GPGPU DataSet Filter (Apple Metal Compute)';
  Width := 980;
  Height := 640;

  FpnlTop := TPanel.Create(Self);
  FpnlTop.Parent := Self;
  FpnlTop.Align := TAlignLayout.Top;
  FpnlTop.Height := 82;
  FpnlTop.StyleLookup := 'panelstyle'; // default FMX panel look
  // FMX TPanel has no BevelOuter; remove that VCL-only line.

  lbl1 := TLabel.Create(Self);
  lbl1.Parent := FpnlTop;
  lbl1.Position.X := 12;
  lbl1.Position.Y := 10;
  lbl1.Text := 'Live Full-Text Search (GPU):';

  FedtSearch := TEdit.Create(Self);
  FedtSearch.Parent := FpnlTop;
  FedtSearch.Position.X := 12;
  FedtSearch.Position.Y := 28;
  FedtSearch.Width := 220;
  FedtSearch.TextPrompt := 'e.g. YUTANI, TERRAFORM, SENSOR...';
  FedtSearch.OnChangeTracking := FilterChanged;

  lbl2 := TLabel.Create(Self);
  lbl2.Parent := FpnlTop;
  lbl2.Position.X := 248;
  lbl2.Position.Y := 10;
  lbl2.Text := 'Category:';

  FcmbCategory := TComboBox.Create(Self);
  FcmbCategory.Parent := FpnlTop;
  FcmbCategory.Position.X := 248;
  FcmbCategory.Position.Y := 28;
  FcmbCategory.Width := 150;
  FcmbCategory.Items.Add('All Categories');
  for I := 1 to 10 do
    FcmbCategory.Items.Add('Category ' + IntToStr(I));
  FcmbCategory.ItemIndex := 0;
  FcmbCategory.OnChange := FilterChanged;

  lbl3 := TLabel.Create(Self);
  lbl3.Parent := FpnlTop;
  lbl3.Position.X := 414;
  lbl3.Position.Y := 10;
  lbl3.Text := 'Min Amount:';

  FspnMinAmount := TSpinBox.Create(Self);
  FspnMinAmount.Parent := FpnlTop;
  FspnMinAmount.Position.X := 414;
  FspnMinAmount.Position.Y := 28;
  FspnMinAmount.Width := 100;
  FspnMinAmount.Min := 0;
  FspnMinAmount.Max := 100000;
  FspnMinAmount.Increment := 500;
  FspnMinAmount.Value := 0;
  FspnMinAmount.OnChange := FilterChanged;

  FbtnBenchmarkCPU := TButton.Create(Self);
  FbtnBenchmarkCPU.Parent := FpnlTop;
  FbtnBenchmarkCPU.Position.X := 532;
  FbtnBenchmarkCPU.Position.Y := 26;
  FbtnBenchmarkCPU.Width := 185;
  FbtnBenchmarkCPU.Height := 25;
  FbtnBenchmarkCPU.Text := 'Benchmark CPU Loop';
  FbtnBenchmarkCPU.OnClick := BenchmarkCPUClick;

  FlblStats := TLabel.Create(Self);
  FlblStats.Parent := FpnlTop;
  FlblStats.Position.X := 12;
  FlblStats.Position.Y := 58;
  FlblStats.Width := 950;
  FlblStats.AutoSize := True;
  FlblStats.StyledSettings := FlblStats.StyledSettings - [TStyledSetting.Style];
  FlblStats.Font.Style := [TFontStyle.fsBold];
  FlblStats.Text := 'Initializing...';

  FStringGrid := TStringGrid.Create(Self);
  FStringGrid.Parent := Self;
  FStringGrid.Align := TAlignLayout.Client;
  FStringGrid.RowCount := 0;
  // NOTE: In FMX, ColumnCount is read-only — create columns via AddObject.
  // Columns are added once in FormCreate after FMemTable exists (see below).
end;

procedure TForm1.FormCreate(Sender: TObject);
var
  SW: TStopwatch;
  Col: TStringColumn;
begin
  BuildUI;

  // Create TStringColumn objects for the grid (FMX requires AddObject, not ColumnCount)
  Col := TStringColumn.Create(FStringGrid);
  Col.Header := 'ID';
  Col.Width := 80;
  FStringGrid.AddObject(Col);

  Col := TStringColumn.Create(FStringGrid);
  Col.Header := 'Category';
  Col.Width := 80;
  FStringGrid.AddObject(Col);

  Col := TStringColumn.Create(FStringGrid);
  Col.Header := 'Amount';
  Col.Width := 110;
  FStringGrid.AddObject(Col);

  Col := TStringColumn.Create(FStringGrid);
  Col.Header := 'ProductName';
  Col.Width := 300;
  FStringGrid.AddObject(Col);

  FStringGrid.RowCount := 0;

  FMemTable := TFDMemTable.Create(Self);
  FMemTable.OnFilterRecord := MemTableFilterRecord;

  FMemTable.FieldDefs.Add('ID', ftInteger);
  FMemTable.FieldDefs.Add('Category', ftInteger);
  FMemTable.FieldDefs.Add('Amount', ftFloat);
  FMemTable.FieldDefs.Add('ProductName', ftString, 40);
  FMemTable.CreateDataSet;

  Self.Cursor := crHourGlass;
  try
    GenerateSampleData(ROW_COUNT);

    FGPUFilter := TDataSetMetalFilter.Create(MAX_GRID_ROWS);
    SetLength(FHitMask, ROW_COUNT + 2);

    // Upload the entire dataset once into GPU VRAM
    SW := TStopwatch.StartNew;
    FGPUFilter.Attach(FMemTable, 'Category', 'Amount', 'ProductName');
    SW.Stop;

    FlblStats.Text := Format('Ready: %d rows uploaded to VRAM (%d MB) in %.1f ms.',
      [ROW_COUNT, (ROW_COUNT * SizeOf(TGPUDataRow)) div (1024 * 1024), SW.Elapsed.TotalMilliseconds]);
  finally
    Self.Cursor := crDefault;
  end;
end;

procedure TForm1.FormShow(Sender: TObject);
var
  I, N: Integer;
begin
  // Guard: only run once
  OnShow := nil;

  // In FMX, Cells[] assignments during FormCreate (before the form is shown)
  // get discarded — populate the initial view now, wrapped in BeginUpdate/EndUpdate.
  FStringGrid.BeginUpdate;
  try
    FMemTable.DisableControls;
    try
      FMemTable.First;
      N := 0;
      while (not FMemTable.Eof) and (N < MAX_GRID_ROWS) do
      begin
        FStringGrid.RowCount := N + 1;
        FStringGrid.Cells[0, N] := FMemTable.FieldByName('ID').AsString;
        FStringGrid.Cells[1, N] := FMemTable.FieldByName('Category').AsString;
        FStringGrid.Cells[2, N] := FMemTable.FieldByName('Amount').AsString;
        FStringGrid.Cells[3, N] := FMemTable.FieldByName('ProductName').AsString;
        Inc(N);
        FMemTable.Next;
      end;
    finally
      FMemTable.EnableControls;
    end;
  finally
    FStringGrid.EndUpdate;
  end;
end;

procedure TForm1.FormDestroy(Sender: TObject);
begin
  FGPUFilter.Free;
end;

procedure TForm1.GenerateSampleData(ARowCount: Integer);
var
  I: Integer;
  ProdName: string;
begin
  RandSeed := 42;
  FMemTable.DisableControls;
  try
    for I := 1 to ARowCount do
    begin
      if I = 420000 then
        ProdName := 'YUTANI TERRAFORM'
      else if I = 875432 then
        ProdName := 'DELPHI GPU BOOST'
      else
        ProdName := BRANDS[Random(10)] + ' ' + ITEMS[Random(10)] + ' ' + MODELS[Random(10)];

      FMemTable.AppendRecord([
        I,
        1 + Random(10),
        Round((10 + Random(999000) / 100) * 100) / 100,
        ProdName
      ]);
    end;
    FMemTable.First;
  finally
    FMemTable.EnableControls;
  end;
end;

procedure TForm1.FilterChanged(Sender: TObject);
begin
  RunGPUFilter;
end;

procedure TForm1.PopulateGrid(const Hits: TIntegerDynArray; TotalMatches: Integer);
var
  I, N: Integer;
begin
if Length(Hits) = 0 then
begin
  FStringGrid.RowCount := 0;
  Exit;
end;
  FStringGrid.BeginUpdate;
  try
    FMemTable.DisableControls;
    try
      N := 0;
      I := 0;
      while (I < Length(Hits)) and (N < MAX_GRID_ROWS) do
      begin
        FMemTable.RecNo := Hits[I]; // fast direct seek, not Locate
        FStringGrid.RowCount := N + 1;
        FStringGrid.Cells[0, N] := FMemTable.FieldByName('ID').AsString;
        FStringGrid.Cells[1, N] := FMemTable.FieldByName('Category').AsString;
        FStringGrid.Cells[2, N] := FMemTable.FieldByName('Amount').AsString;
        FStringGrid.Cells[3, N] := FMemTable.FieldByName('ProductName').AsString;
        Inc(N);
        Inc(I);
      end;
    finally
      FMemTable.EnableControls;
    end;
  finally
    FStringGrid.EndUpdate;
  end;
end;

procedure TForm1.RunGPUFilter;
var
  SW: TStopwatch;
  Hits: TIntegerDynArray;
  TotalMatches, I, N: Integer;
  HasFilter: Boolean;
begin
  if not Assigned(FGPUFilter) then Exit;

  HasFilter := (Trim(FedtSearch.Text) <> '') or (FcmbCategory.ItemIndex > 0) or (FspnMinAmount.Value > 0);
  if not HasFilter then
  begin
    FUseFilterMask := False;
    FMemTable.Filtered := False;
    FlblStats.Text := Format('Showing all %d rows (no filter active).', [ROW_COUNT]);

    // Repopulate the grid with the first rows
    FStringGrid.BeginUpdate;
    try
      FMemTable.DisableControls;
      try
        FMemTable.First;
        N := 0;
        while (not FMemTable.Eof) and (N < MAX_GRID_ROWS) do
        begin
          FStringGrid.RowCount := N + 1;
          FStringGrid.Cells[0, N] := FMemTable.FieldByName('ID').AsString;
          FStringGrid.Cells[1, N] := FMemTable.FieldByName('Category').AsString;
          FStringGrid.Cells[2, N] := FMemTable.FieldByName('Amount').AsString;
          FStringGrid.Cells[3, N] := FMemTable.FieldByName('ProductName').AsString;
          Inc(N);
          FMemTable.Next;
        end;
      finally
        FMemTable.EnableControls;
      end;
    finally
      FStringGrid.EndUpdate;
    end;
    Exit;
  end;

  // Execute parallel OpenGL 4.3 Compute Shader query
  SW := TStopwatch.StartNew;
  Hits := FGPUFilter.Filter(FedtSearch.Text, FcmbCategory.ItemIndex, FspnMinAmount.Value, TotalMatches);
  SW.Stop;

  // Update fast O(1) lookup bitmask (used by the CPU benchmark comparison path)
  if Length(FHitMask) > 0 then
    FillChar(Pointer(FHitMask)^, Length(FHitMask), 0);

  for I := 0 to High(Hits) do
    if (Hits[I] >= 1) and (Hits[I] < Length(FHitMask)) then
      FHitMask[Hits[I]] := 1;

  FUseFilterMask := True;

  // Populate grid directly from Hits[] using RecNo (fast seek)
  PopulateGrid(Hits, TotalMatches);

  // Apply filter mask to the underlying dataset (keeps RecNo positions consistent)
  FMemTable.DisableControls;
  try
    FMemTable.Filtered := False;
    FMemTable.Filtered := True;
  finally
    FMemTable.EnableControls;
  end;

  FlblStats.Text := Format('GPU Filter: %d matches found in %.2f ms! (Grid capped at %d rows)',
    [TotalMatches, SW.Elapsed.TotalMilliseconds, MAX_GRID_ROWS]);
end;

procedure TForm1.MemTableFilterRecord(DataSet: TDataSet; var Accept: Boolean);
var
  RowID: Integer;
begin
  if not FUseFilterMask then
  begin
    Accept := True;
    Exit;
  end;
  // Match directly against the 1-based ID column (1..ROW_COUNT)
  RowID := DataSet.Fields[0].AsInteger;
  Accept := (RowID >= 1) and (RowID < Length(FHitMask)) and (FHitMask[RowID] = 1);
end;

procedure TForm1.BenchmarkCPUClick(Sender: TObject);
var
  SW: TStopwatch;
  SearchUpper: string;
  TargetCat, CpuMatches: Integer;
  MinAmt: Single;
  FldCat, FldAmt, FldTxt: TField;
  sText:String;
begin
  SearchUpper := UpperCase(Trim(FedtSearch.Text));
  TargetCat := FcmbCategory.ItemIndex;
  MinAmt := FspnMinAmount.Value;

  FMemTable.DisableControls;
  try
    FMemTable.Filtered := False;
    FldCat := FMemTable.FieldByName('Category');
    FldAmt := FMemTable.FieldByName('Amount');
    FldTxt := FMemTable.FieldByName('ProductName');

    // Classic sequential CPU table scan for direct speed comparison
    CpuMatches := 0;
    SW := TStopwatch.StartNew;
    FMemTable.First;
    while not FMemTable.Eof do
    begin
      if ((TargetCat <= 0) or (FldCat.AsInteger = TargetCat)) and
         (FldAmt.AsFloat >= MinAmt) and
         ((SearchUpper = '') or ContainsText(FldTxt.AsString, SearchUpper)) then
      begin
        Inc(CpuMatches);
      end;
      FMemTable.Next;
    end;
    SW.Stop;
  finally
    FMemTable.EnableControls;
  end;

  if FUseFilterMask then
    FMemTable.Filtered := True;

  sText := Format('Classic CPU Loop over %d rows:'#13#10 +
    'Matches: %d'#13#10 +
    'Duration: %.2f ms',
    [ROW_COUNT, CpuMatches, SW.Elapsed.TotalMilliseconds]);

  memoLog.Lines.Add(sText);
//  ShowMessage(sText);
end;

end.