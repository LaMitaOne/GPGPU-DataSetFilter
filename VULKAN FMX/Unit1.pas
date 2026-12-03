// Unit1.pas
{*******************************************************************************
  Unit1.pas
  FireMonkey demo for uDataSetVulkanFilter (Vulkan 1.1+ Compute Shader)

  Populates an in-memory TFDMemTable with 1,000,000 rows, uploads the indexed
  columns to GPU VRAM, and compares real-time GPU filtering against a classic
  single-threaded CPU dataset scan.
*******************************************************************************}
unit Unit1;

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.Diagnostics, System.StrUtils, FMX.Types, FMX.Controls, FMX.Forms,
  FMX.Graphics, FMX.Dialogs, FMX.StdCtrls, FMX.Controls.Presentation, FMX.Edit,
  FMX.ListBox, FMX.SpinBox, FMX.Grid.Style, FMX.Grid, FMX.ScrollBox, Data.DB,
  FireDAC.Stan.Intf, FireDAC.Stan.Option, FireDAC.Stan.Param, FireDAC.Stan.Error,
  FireDAC.DatS, FireDAC.Phys.Intf, FireDAC.DApt.Intf, FireDAC.Comp.DataSet,
  FireDAC.Comp.Client, uDataSetVulkanFilter;

type
  TForm1 = class(TForm)
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
  private
    FpnlTop: TPanel;
    FedtSearch: TEdit;
    FcmbCategory: TComboBox;
    FspnMinAmount: TSpinBox;
    FbtnBenchmarkCPU: TButton;
    FlblStats: TLabel;
    FStringGrid: TStringGrid;

    FMemTable: TFDMemTable;
    FGPUFilter: TDataSetVulkanFilter;
    FHitMask: array of Byte;
    FUseFilterMask: Boolean;

    procedure BuildUI;
    procedure GenerateSampleData(ARowCount: Integer);
    procedure FilterChanged(Sender: TObject);
    procedure BenchmarkCPUClick(Sender: TObject);
    procedure MemTableFilterRecord(DataSet: TDataSet; var Accept: Boolean);
    procedure RunGPUFilter;
    procedure PopulateGrid(const Hits: TIntegerDynArray);
    procedure ClearGrid;
  public
  end;

var
  Form1: TForm1;

implementation

{$R *.fmx}

const
  ROW_COUNT = 1000000; // 1 million sample records
  MAX_GRID_ROWS = 2000; // Cap grid display for performance

  BRANDS: array[0..9] of string = ('YUTANI', 'ULTRA', 'NANO', 'HYPER', 'CYBER', 'QUANTUM', 'TURBO', 'MEGA', 'CORE', 'PRIME');
  ITEMS: array[0..9] of string = ('SENSOR', 'MODULE', 'SERVER', 'DISPLAY', 'BATTERY', 'ENGINE', 'SCANNER', 'ROUTER', 'VALVE', 'DRIVE');
  MODELS: array[0..9] of string = ('MK-IV', 'X200', 'V3', 'LITE', 'MAX', 'PRO', 'PLUS', 'ALPHA', 'EDITION', 'HD');

procedure TForm1.BuildUI;
var
  lbl1, lbl2, lbl3: TLabel;
  I: Integer;
  Col: TStringColumn;
begin
  Caption := 'Delphi GPGPU DataSet Filter (Vulkan Compute Shader) - FMX';
  Width := 980;
  Height := 640;
  Position := TFormPosition.ScreenCenter;

  FpnlTop := TPanel.Create(Self);
  FpnlTop.Parent := Self;
  FpnlTop.Align := TAlignLayout.Top;
  FpnlTop.Height := 82;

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
  FStringGrid.Options := FStringGrid.Options + [TGridOption.RowSelect, TGridOption.AlwaysShowSelection];

  // Create 4 TStringColumns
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
  Col.Width := 120;
  FStringGrid.AddObject(Col);

  Col := TStringColumn.Create(FStringGrid);
  Col.Header := 'ProductName';
  Col.Width := 300;
  FStringGrid.AddObject(Col);
end;

procedure TForm1.FormCreate(Sender: TObject);
var
  SW: TStopwatch;
begin
  BuildUI;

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

    FGPUFilter := TDataSetVulkanFilter.Create(100000);
    SetLength(FHitMask, ROW_COUNT + 2);

    // Upload the entire dataset once into GPU VRAM
    SW := TStopwatch.StartNew;
    FGPUFilter.Attach(FMemTable, 'Category', 'Amount', 'ProductName');
    SW.Stop;

    FlblStats.Text := Format('Ready: %d rows uploaded to VRAM (%d MB) in %.1f ms.', [ROW_COUNT, (ROW_COUNT * SizeOf(TGPUDataRow)) div (1024 * 1024), SW.Elapsed.TotalMilliseconds]);
  finally
    Self.Cursor := crDefault;
  end;
  FStringGrid.RowCount := 2000;
  FMemTable.First;
  for var I := 0 to 1999 do
  begin
    FStringGrid.Cells[0, I] := FMemTable.FieldByName('ID').AsString;
    FStringGrid.Cells[1, I] := FMemTable.FieldByName('Category').AsString;
    FStringGrid.Cells[2, I] := FormatFloat('#,##0.00', FMemTable.FieldByName('Amount').AsFloat);
    FStringGrid.Cells[3, I] := FMemTable.FieldByName('ProductName').AsString;
    FMemTable.Next;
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

      FMemTable.AppendRecord([I, 1 + Random(10), Round((10 + Random(999000) / 100) * 100) / 100, ProdName]);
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

procedure TForm1.ClearGrid;
begin
  FStringGrid.RowCount := 1; // Keep header row
end;

procedure TForm1.PopulateGrid(const Hits: TIntegerDynArray);
var
  I, ShowCount, RecIdx: Integer;
  Bookmark: TBookmark;
begin
  ShowCount := Length(Hits);
  if ShowCount > MAX_GRID_ROWS then
    ShowCount := MAX_GRID_ROWS;

  FStringGrid.RowCount := ShowCount;
  if ShowCount = 0 then
    Exit;

  FMemTable.DisableControls;
  try
    Bookmark := FMemTable.GetBookmark;
    try
      for I := 0 to ShowCount - 1 do
      begin
        RecIdx := Hits[I];
        if (RecIdx >= 1) and (RecIdx <= FMemTable.RecordCount) then
        begin
          FMemTable.RecNo := RecIdx;
          FStringGrid.Cells[0, I] := FMemTable.FieldByName('ID').AsString;
          FStringGrid.Cells[1, I] := FMemTable.FieldByName('Category').AsString;
          FStringGrid.Cells[2, I] := FormatFloat('#,##0.00', FMemTable.FieldByName('Amount').AsFloat);
          FStringGrid.Cells[3, I] := FMemTable.FieldByName('ProductName').AsString;
        end;
      end;
    finally
      if FMemTable.BookmarkValid(Bookmark) then
        FMemTable.GotoBookmark(Bookmark);
      FMemTable.FreeBookmark(Bookmark);
    end;
  finally
    FMemTable.EnableControls;
  end;
end;

procedure TForm1.RunGPUFilter;
var
  SW: TStopwatch;
  Hits: TIntegerDynArray;
  TotalMatches, I: Integer;
  HasFilter: Boolean;
  DisplayedCount: Integer;
begin
  if not Assigned(FGPUFilter) then
    Exit;

  HasFilter := (Trim(FedtSearch.Text) <> '') or (FcmbCategory.ItemIndex > 0) or (FspnMinAmount.Value > 0);
  if not HasFilter then
  begin
    FUseFilterMask := False;
    FMemTable.Filtered := False;
    ClearGrid;
    FlblStats.Text := Format('Showing all %d rows (no filter active).', [ROW_COUNT]);
    Exit;
  end;

  // Execute parallel Vulkan 1.1+ Compute Shader query
  SW := TStopwatch.StartNew;
  Hits := FGPUFilter.Filter(FedtSearch.Text, FcmbCategory.ItemIndex, FspnMinAmount.Value, TotalMatches);
  SW.Stop;

  // Update fast O(1) lookup bitmask
  if Length(FHitMask) > 0 then
    FillChar(Pointer(FHitMask)^, Length(FHitMask), 0);

  for I := 0 to High(Hits) do
    if (Hits[I] >= 1) and (Hits[I] < Length(FHitMask)) then
      FHitMask[Hits[I]] := 1;

  FUseFilterMask := True;

  // Display up to MAX_GRID_ROWS matching rows
  PopulateGrid(Hits);
  DisplayedCount := FStringGrid.RowCount - 1; // Exclude header

  FlblStats.Text := Format('GPU Filter: %d matches found in %.2f ms! (Grid showing %d rows)', [TotalMatches, SW.Elapsed.TotalMilliseconds, DisplayedCount]);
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
      if ((TargetCat <= 0) or (FldCat.AsInteger = TargetCat)) and (FldAmt.AsFloat >= MinAmt) and ((SearchUpper = '') or ContainsText(FldTxt.AsString, SearchUpper)) then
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

  ShowMessage(Format('Classic CPU Loop over %d rows:'#13#10 + 'Matches: %d'#13#10 + 'Duration: %.2f ms', [ROW_COUNT, CpuMatches, SW.Elapsed.TotalMilliseconds]));
end;

end.

