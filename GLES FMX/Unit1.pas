{*******************************************************************************
  Unit1.pas v1.0 — FireMonkey demo for uDataSetGLESFilter
  Cross-platform (Windows / Linux / Android) GPU Compute Shader demo.
  Populates a 1,000,000-row TFDMemTable and benchmarks GPU vs CPU filtering.
  Author: LaMitaOne
*******************************************************************************}
unit Unit1;

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.Diagnostics, System.StrUtils, FMX.SpinBox, FMX.EditBox,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs,
  FMX.Controls.Presentation, FMX.StdCtrls, FMX.Edit, FMX.ListBox,
  FMX.Layouts, FMX.Grid, FMX.Grid.Style, FMX.ScrollBox, FMX.Objects,
  Data.DB, FireDAC.Stan.Intf, FireDAC.Stan.Option, FireDAC.Stan.Param,
  FireDAC.Stan.Error, FireDAC.DatS, FireDAC.Phys.Intf, FireDAC.DApt.Intf,
  FireDAC.Comp.DataSet, FireDAC.Comp.Client,
  uDataSetGLESFilter;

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
    FGPUFilter: TDataSetGLESFilter;
    FHitMask: array of Byte;
    FUseFilterMask: Boolean;

    procedure BuildUI;
    procedure GenerateSampleData(ARowCount: Integer);
    procedure FilterChanged(Sender: TObject);
    procedure BenchmarkCPUClick(Sender: TObject);
    procedure RunGPUFilter;
    procedure RefreshGrid;
  public
  end;

var
  Form1: TForm1;

implementation

{$R *.fmx}

const
  ROW_COUNT     = 1000000;   // 1 million rows on desktop; reduce on Android below
  MAX_GRID_ROWS = 2000;      // never try to paint 1M rows in FMX

  BRANDS: array[0..9] of string = (
    'YUTANI', 'ULTRA', 'NANO', 'HYPER', 'CYBER',
    'QUANTUM', 'TURBO', 'MEGA', 'CORE', 'PRIME');
  ITEMS: array[0..9] of string = (
    'SENSOR', 'MODULE', 'SERVER', 'DISPLAY', 'BATTERY',
    'ENGINE', 'SCANNER', 'ROUTER', 'VALVE', 'DRIVE');
  MODELS: array[0..9] of string = (
    'MK-IV', 'X200', 'V3', 'LITE', 'MAX',
    'PRO', 'PLUS', 'ALPHA', 'EDITION', 'HD');

{ --------------------------------------------------------------------------- }

procedure TForm1.BuildUI;
var
  Lbl1, Lbl2, Lbl3: TLabel;
  I: Integer;
begin
  Caption  := 'Delphi GPGPU DataSet Filter — FMX (OpenGL 4.3 / GLES 3.1)';
  Width    := 1000;
  Height   := 660;
  Position := TFormPosition.ScreenCenter;

  // ---- Top panel -----------------------------------------------------------
  FpnlTop            := TPanel.Create(Self);
  FpnlTop.Parent     := Self;
  FpnlTop.Align      := TAlignLayout.Top;
  FpnlTop.Height     := 88;
  FpnlTop.Margins.Top := 0;

  Lbl1           := TLabel.Create(Self);
  Lbl1.Parent    := FpnlTop;
  Lbl1.Position.X := 12;  Lbl1.Position.Y := 10;
  Lbl1.Text      := 'Live Full-Text Search (GPU):';

  FedtSearch           := TEdit.Create(Self);
  FedtSearch.Parent    := FpnlTop;
  FedtSearch.Position.X := 12;  FedtSearch.Position.Y := 28;
  FedtSearch.Width     := 220;
  FedtSearch.TextPrompt := 'e.g. YUTANI, SENSOR, TERRAFORM...';
  FedtSearch.OnChange  := FilterChanged;

  Lbl2           := TLabel.Create(Self);
  Lbl2.Parent    := FpnlTop;
  Lbl2.Position.X := 248;  Lbl2.Position.Y := 10;
  Lbl2.Text      := 'Category:';

  FcmbCategory           := TComboBox.Create(Self);
  FcmbCategory.Parent    := FpnlTop;
  FcmbCategory.Position.X := 248;  FcmbCategory.Position.Y := 28;
  FcmbCategory.Width     := 150;
  FcmbCategory.Items.Add('All Categories');
  for I := 1 to 10 do
    FcmbCategory.Items.Add('Category ' + IntToStr(I));
  FcmbCategory.ItemIndex := 0;
  FcmbCategory.OnChange  := FilterChanged;

  Lbl3           := TLabel.Create(Self);
  Lbl3.Parent    := FpnlTop;
  Lbl3.Position.X := 414;  Lbl3.Position.Y := 10;
  Lbl3.Text      := 'Min Amount:';

  FspnMinAmount            := TSpinBox.Create(Self);
  FspnMinAmount.Parent     := FpnlTop;
  FspnMinAmount.Position.X := 414;  FspnMinAmount.Position.Y := 28;
  FspnMinAmount.Width      := 100;
  FspnMinAmount.Min        := 0;
  FspnMinAmount.Max        := 100000;
  FspnMinAmount.Value      := 0;
  FspnMinAmount.Increment  := 500;
  FspnMinAmount.OnChange   := FilterChanged;

  FbtnBenchmarkCPU            := TButton.Create(Self);
  FbtnBenchmarkCPU.Parent     := FpnlTop;
  FbtnBenchmarkCPU.Position.X := 532;  FbtnBenchmarkCPU.Position.Y := 28;
  FbtnBenchmarkCPU.Width      := 185;
  FbtnBenchmarkCPU.Height     := 28;
  FbtnBenchmarkCPU.Text       := 'Benchmark CPU Loop';
  FbtnBenchmarkCPU.OnClick    := BenchmarkCPUClick;

  FlblStats                := TLabel.Create(Self);
  FlblStats.Parent         := FpnlTop;
  FlblStats.Position.X     := 12;
  FlblStats.Position.Y     := 60;
  FlblStats.Width          := 960;
  FlblStats.AutoSize       := True;
  FlblStats.StyledSettings := FlblStats.StyledSettings - [TStyledSetting.Style];
  FlblStats.Font.Style     := [TFontStyle.fsBold];
  FlblStats.Text           := 'Initializing...';


   // ---- Grid ---------------------------------------------------------------
  FStringGrid             := TStringGrid.Create(Self);
  FStringGrid.Parent      := Self;
  FStringGrid.Align       := TAlignLayout.Client;
  FStringGrid.Margins.Top := 0;
  FStringGrid.RowCount    := 1;

  var Col: TStringColumn;
  Col := TStringColumn.Create(FStringGrid); Col.Header := 'ID';          Col.Width := 80;  FStringGrid.AddObject(Col);
  Col := TStringColumn.Create(FStringGrid); Col.Header := 'Category';    Col.Width := 80;  FStringGrid.AddObject(Col);
  Col := TStringColumn.Create(FStringGrid); Col.Header := 'Amount';      Col.Width := 100; FStringGrid.AddObject(Col);
  Col := TStringColumn.Create(FStringGrid); Col.Header := 'ProductName'; Col.Width := 400; FStringGrid.AddObject(Col);

  FStringGrid.Options := FStringGrid.Options + [TGridOption.RowSelect];

end;

{ --------------------------------------------------------------------------- }

procedure TForm1.FormCreate(Sender: TObject);
var
  SW: TStopwatch;
  RowCap: Integer;
begin
  BuildUI;

  FMemTable := TFDMemTable.Create(Self);
  FMemTable.FieldDefs.Add('ID', ftInteger);
  FMemTable.FieldDefs.Add('Category', ftInteger);
  FMemTable.FieldDefs.Add('Amount', ftFloat);
  FMemTable.FieldDefs.Add('ProductName', ftString, 40);
  FMemTable.CreateDataSet;

  Self.Cursor := crHourGlass;
  try
    {$IFDEF ANDROID}
    RowCap := 200000;   // mobile-safe
    {$ELSE}
    RowCap := ROW_COUNT;
    {$ENDIF}

    GenerateSampleData(RowCap);

    FGPUFilter := TDataSetGLESFilter.Create(100000);
    SetLength(FHitMask, RowCap + 2);

    SW := TStopwatch.StartNew;
    FGPUFilter.Attach(FMemTable, 'Category', 'Amount', 'ProductName');
    SW.Stop;

    FlblStats.Text := Format('Ready: %d rows uploaded to VRAM (%d MB) in %.1f ms.',
      [RowCap, (RowCap * SizeOf(TGPUDataRow)) div (1024 * 1024),
       SW.Elapsed.TotalMilliseconds]);

    FUseFilterMask := False;
    RefreshGrid;
  finally
    Self.Cursor := crDefault;
  end;
end;

procedure TForm1.FormDestroy(Sender: TObject);
begin
  FGPUFilter.Free;
end;

{ --------------------------------------------------------------------------- }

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
        ProdName := BRANDS[Random(10)] + ' ' + ITEMS[Random(10)] +
                    ' ' + MODELS[Random(10)];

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

{ --------------------------------------------------------------------------- }

procedure TForm1.FilterChanged(Sender: TObject);
begin
  RunGPUFilter;
end;

procedure TForm1.RunGPUFilter;
var
  SW: TStopwatch;
  Hits: TArray<Integer>;
  TotalMatches, I: Integer;
  HasFilter: Boolean;
  RowId: Integer;
begin
  if not Assigned(FGPUFilter) then Exit;

  HasFilter := (Trim(FedtSearch.Text) <> '') or
               (FcmbCategory.ItemIndex > 0) or
               (FspnMinAmount.Value > 0);

  if not HasFilter then
  begin
    FUseFilterMask := False;
    FlblStats.Text := Format('Showing all %d rows (no filter active).',
      [FGPUFilter.RowCount]);
    RefreshGrid;
    Exit;
  end;

  SW := TStopwatch.StartNew;
  Hits := FGPUFilter.Filter(FedtSearch.Text, FcmbCategory.ItemIndex,
                            FspnMinAmount.Value, TotalMatches);
  SW.Stop;

  if Length(FHitMask) > 0 then
    FillChar(Pointer(FHitMask)^, Length(FHitMask), 0);

  for I := 0 to High(Hits) do
  begin
    RowId := Hits[I];
    if (RowId >= 1) and (RowId < Length(FHitMask)) then
      FHitMask[RowId] := 1;
  end;

  FUseFilterMask := True;
  RefreshGrid;

  FlblStats.Text := Format('GPU Filter: %d matches in %.2f ms (grid capped at %d rows)',
    [TotalMatches, SW.Elapsed.TotalMilliseconds, MAX_GRID_ROWS]);
end;

{ --------------------------------------------------------------------------- }

procedure TForm1.RefreshGrid;
var
  RowId, GridRow: Integer;
  FldId, FldCat, FldAmt, FldTxt: TField;
begin
  FMemTable.DisableControls;
  try
    FldId  := FMemTable.FieldByName('ID');
    FldCat := FMemTable.FieldByName('Category');
    FldAmt := FMemTable.FieldByName('Amount');
    FldTxt := FMemTable.FieldByName('ProductName');

    FStringGrid.BeginUpdate;
    try
      FStringGrid.RowCount := 1;
      GridRow := 1;
      FMemTable.First;
      while (not FMemTable.Eof) and (GridRow <= MAX_GRID_ROWS) do
      begin
        RowId := FldId.AsInteger;
        if (not FUseFilterMask) or
           ((RowId >= 1) and (RowId < Length(FHitMask)) and (FHitMask[RowId] = 1)) then
        begin
          if FStringGrid.RowCount <= GridRow then
            FStringGrid.RowCount := GridRow + 1;
          FStringGrid.Cells[0, GridRow] := IntToStr(RowId);
          FStringGrid.Cells[1, GridRow] := IntToStr(FldCat.AsInteger);
          FStringGrid.Cells[2, GridRow] := FormatFloat('0.00', FldAmt.AsFloat);
          FStringGrid.Cells[3, GridRow] := FldTxt.AsString;
          Inc(GridRow);
        end;
        FMemTable.Next;
      end;
    finally
      FStringGrid.EndUpdate;
    end;
  finally
    FMemTable.EnableControls;
  end;
end;

{ --------------------------------------------------------------------------- }

procedure TForm1.BenchmarkCPUClick(Sender: TObject);
var
  SW: TStopwatch;
  SearchUpper: string;
  TargetCat, CpuMatches, RowId: Integer;
  MinAmt: Single;
  FldCat, FldAmt, FldTxt: TField;
begin
  SearchUpper := UpperCase(Trim(FedtSearch.Text));
  TargetCat   := FcmbCategory.ItemIndex;
  MinAmt      := FspnMinAmount.Value;

  FMemTable.DisableControls;
  try
    FldCat := FMemTable.FieldByName('Category');
    FldAmt := FMemTable.FieldByName('Amount');
    FldTxt := FMemTable.FieldByName('ProductName');

    CpuMatches := 0;
    SW := TStopwatch.StartNew;
    FMemTable.First;
    while not FMemTable.Eof do
    begin
      if ((TargetCat <= 0) or (FldCat.AsInteger = TargetCat)) and
         (FldAmt.AsFloat >= MinAmt) and
         ((SearchUpper = '') or ContainsText(FldTxt.AsString, SearchUpper)) then
        Inc(CpuMatches);
      FMemTable.Next;
    end;
    SW.Stop;
    RowId := FMemTable.RecordCount;
  finally
    FMemTable.EnableControls;
  end;

  ShowMessage(Format(
    'Classic CPU Loop over %d rows:'#13#10 +
    'Matches: %d'#13#10 +
    'Duration: %.2f ms',
    [RowId, CpuMatches, SW.Elapsed.TotalMilliseconds]));
end;

end.