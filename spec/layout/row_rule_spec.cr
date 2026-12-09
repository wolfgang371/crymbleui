require "../spec_helper"
require "../../src/testing/driver"
require "../../src/widgets/file_dialog"
require "../../src/widgets/dir_picker"

# A row centres EVERY child in the band of its tallest child, Expanded ones too: `pad + (band - h) // 2`, floored
# onto the layout grid (FlexLayout.center_offsets, the one owner) - an HStack and each row of a FlowLayout alike. A
# column keeps every child at its start edge; a row stretched taller than its tallest child keeps the band at its top.

private class RrBox < CrymbleUI::Widget
  def initialize(@w : Float64, @h : Float64, id : String? = nil)
    super(id: id)
  end

  def perform_measure(c : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    CrymbleUI::Size.new(c.constrain_width(@w), c.constrain_height(@h))
  end

  def perform_layout(c : CrymbleUI::BoxConstraints, pos : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(pos, measure(c))
  end

  def to_primitives(b : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# Measures one height, is laid out another (a child whose bounds a skipped layout kept): the cursor must follow its
# bounds
private class RrStaleBox < RrBox
  def initialize(w : Float64, h : Float64, @laid_out_h : Float64)
    super(w, h)
  end

  def perform_layout(c : CrymbleUI::BoxConstraints, pos : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(pos, CrymbleUI::Size.new(measure(c).width, @laid_out_h))
  end
end

private def rr_loose(w : Float64, h : Float64) : CrymbleUI::BoxConstraints
  CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(w, h))
end

# The rule on the grid, independent of the code: the half, floored onto the 1/256 px layout grid
private def rr_centred(top : Float64, band : Float64, h : Float64) : Float64
  top + ((band - h) * 128.0).floor / 256.0
end

# A widget's vertical centre in window space, as the cursor meets it
private def rr_centre(w : CrymbleUI::Widget) : Float64
  r = w.viewport_bounds
  r.y + r.height / 2
end

private def rr_expanded(child : CrymbleUI::Widget, fill_area = false) : CrymbleUI::Expanded
  CrymbleUI::Expanded.new(fill_area: fill_area).tap(&.add_child(child))
end

private class RrDialogApp < CrymbleUI::App
  getter file : CrymbleUI::FileDialog
  getter picker : CrymbleUI::DirPicker

  def initialize(dir : String, @show_picker : Bool)
    super()
    @file = CrymbleUI::FileDialog.new("Load file...", "*.cr", dir, id: "fd") { |_| }
    @picker = CrymbleUI::DirPicker.new(dir, id: "dp") { |_| }
    @show_picker ? @picker.open : @file.open
  end

  def build : CrymbleUI::Widget
    window("Rows", 1200, 800) do
      text("main", id: "main")
      @show_picker ? dir_picker(@picker) : file_dialog(@file)
    end
  end
end

describe "a row centres every child in its tallest child" do
  it "centres each child of each FlowLayout row in that row's tallest child; row tops chained by vspacing" do
    flow = CrymbleUI::FlowLayout.new(hspacing: 5.0, vspacing: 4.0, padding: 3.0)
    heights = [14.0, 20.0, 24.0, 20.0, 15.0] # a text, a button, a combo; a button, an odd-height text
    kids = heights.map { |h| RrBox.new(40.0, h) }
    kids.each { |k| flow.add_child(k) }
    flow.layout(rr_loose(136.0, 999.0), CrymbleUI::Vec2.zero) # 3 x 40 + 2 x 5 + 2 x 3: three per row
    kids.map(&.bounds.x).should eq([3.0, 48.0, 93.0, 3.0, 48.0])
    row2 = 3.0 + 24.0 + 4.0
    kids.map(&.bounds.y).should eq([rr_centred(3.0, 24.0, 14.0), rr_centred(3.0, 24.0, 20.0), 3.0,
                                    row2, rr_centred(row2, 20.0, 15.0)])
    kids[4].bounds.y.should eq(row2 + 2.5) # on the grid, not rounded
    flow.bounds.height.should eq(3.0 + 24.0 + 4.0 + 20.0 + 3.0)
    flow.measure(rr_loose(136.0, 999.0)).should eq(flow.bounds.size)
  end

  it "starts a FlowLayout's next row below a centred child's actual bottom, not below the band" do
    flow = CrymbleUI::FlowLayout.new(hspacing: 0.0, vspacing: 0.0)
    tall = RrBox.new(40.0, 24.0)
    short = RrStaleBox.new(40.0, 14.0, 24.0) # centred by its measure (offset 5), laid out 24 high: bottom 29
    after = RrBox.new(40.0, 10.0)
    [tall, short, after].each { |k| flow.add_child(k) }
    flow.layout(rr_loose(85.0, 999.0), CrymbleUI::Vec2.zero)
    short.bounds.y.should eq(5.0)
    after.bounds.x.should eq(0.0) # coverage: it wrapped
    after.bounds.y.should eq(short.bounds.bottom)
  end

  it "centres an Expanded child shorter than a fixed sibling in the row" do
    row = CrymbleUI::HStack.new(spacing: 0.0)
    tall = RrBox.new(20.0, 30.0)
    leaf = RrBox.new(20.0, 10.0)
    row.add_child(tall)
    row.add_child(exp = rr_expanded(leaf))
    row.layout(rr_loose(300.0, 200.0), CrymbleUI::Vec2.zero)
    tall.bounds.y.should eq(0.0)
    exp.bounds.y.should eq(10.0)
    exp.bounds.height.should eq(10.0)
  end

  it "centres a short fixed child beside a tall Expanded block - the block is the band (the rule's cost)" do
    row = CrymbleUI::HStack.new(spacing: 4.0, padding: 2.0)
    label = RrBox.new(30.0, 14.0)
    row.add_child(label)
    row.add_child(exp = rr_expanded(RrBox.new(50.0, 101.0)))
    row.layout(rr_loose(400.0, 300.0), CrymbleUI::Vec2.zero)
    exp.bounds.y.should eq(2.0)
    label.bounds.y.should eq(rr_centred(2.0, 101.0, 14.0))
    row.bounds.height.should eq(105.0)
  end

  it "makes a fill_area Expanded in a row the band: it answers the cross bound, its siblings centre in it" do
    row = CrymbleUI::HStack.new(spacing: 0.0)
    fixed = RrBox.new(40.0, 20.0)
    row.add_child(fixed)
    row.add_child(exp = rr_expanded(RrBox.new(10.0, 10.0), fill_area: true))
    row.layout(rr_loose(300.0, 100.0), CrymbleUI::Vec2.zero)
    exp.bounds.height.should eq(100.0)
    exp.bounds.y.should eq(0.0)
    fixed.bounds.y.should eq(40.0)
  end

  it "keeps the band at the top of a row stretched taller than its tallest child (guard)" do
    row = CrymbleUI::HStack.new(spacing: 0.0)
    short = RrBox.new(20.0, 10.0)
    tall = RrBox.new(20.0, 30.0)
    row.add_child(short)
    row.add_child(tall)
    row.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(200.0, 100.0)), CrymbleUI::Vec2.zero)
    row.bounds.height.should eq(100.0)
    tall.bounds.y.should eq(0.0)
    short.bounds.y.should eq(10.0)
  end

  it "keeps every child of a column at its start edge, an Expanded one too (guard)" do
    col = CrymbleUI::VStack.new(spacing: 0.0, padding: 3.0)
    narrow = RrBox.new(20.0, 10.0)
    wide = RrBox.new(80.0, 10.0)
    loose = CrymbleUI::Expanded.new(fit: :loose).tap(&.add_child(RrBox.new(30.0, 10.0)))
    col.add_child(narrow)
    col.add_child(wide)
    col.add_child(loose)
    col.layout(rr_loose(300.0, 200.0), CrymbleUI::Vec2.zero)
    [narrow, wide, loose].map(&.bounds.x).should eq([3.0, 3.0, 3.0])
  end

  it "sets a label level with the expanded text field beside it (a form row)" do
    app = RrDialogApp.new(Dir.current, show_picker: false)
    ui = CrymbleUI::Testing::Driver.new(app)
    field = ui.find("fd_filename")
    row = field.parent.not_nil!.parent.not_nil!
    row.should be_a(CrymbleUI::HStack)
    label = row.children.first.as(CrymbleUI::Text)
    label.text.should eq("Filename:")
    (label.viewport_bounds.height < field.viewport_bounds.height).should be_true # coverage: they differ
    (rr_centre(label) - rr_centre(field)).abs.should be <= 1.0 / 512
    (rr_centre(ui.find("fd_all_files")) - rr_centre(field)).abs.should be <= 1.0 / 512
  end

  it "sets the dir picker's checkbox level with its expanded name field" do
    app = RrDialogApp.new(Dir.current, show_picker: true)
    ui = CrymbleUI::Testing::Driver.new(app)
    field = ui.find("dp_filename")
    box = ui.find("dp_hidden")
    (box.viewport_bounds.height < field.viewport_bounds.height).should be_true
    (rr_centre(box) - rr_centre(field)).abs.should be <= 1.0 / 512
  end

  it "sets the breadcrumb's \"/\" level with the folder buttons beside it" do
    app = RrDialogApp.new(Dir.current, show_picker: false)
    ui = CrymbleUI::Testing::Driver.new(app)
    part = ui.find("fd_path_1")
    flow = part.parent.not_nil!
    flow.should be_a(CrymbleUI::FlowLayout)
    slash = flow.children[flow.children.index!(part) + 1].as(CrymbleUI::Text)
    slash.text.should eq("/")
    (slash.viewport_bounds.height < part.viewport_bounds.height).should be_true
    (rr_centre(slash) - rr_centre(part)).abs.should be <= 1.0 / 512
  end
end
