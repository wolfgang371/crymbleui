require "../spec_helper"

# Nested Expanded children on an unbounded main axis: a stack measures an Expanded child twice (its natural extent,
# then its share), and each of those answers asks the stack inside it again. Within one layout (or one measure)
# every level is asked at most two distinct constraints - the natural one and its share, which the measure contract
# makes agree from level to level - so a stack that keeps its answers plans each level a constant number of times,
# however deep the chain.

# A leaf 40 x 20 at the zoom (constrained) that counts how often it is measured; its width set at run time
# marks layout, as every size-changing write does
private class FdLeaf < CrymbleUI::Widget
  getter computes = 0

  def initialize(@w : Float64 = 40.0)
    super()
  end

  def w=(@w : Float64) : Nil
    mark_needs_layout
  end

  def perform_measure(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    @computes &+= 1
    size(constraints)
  end

  # Its layout does not measure: the count is the plans' alone
  def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
    @bounds = CrymbleUI::Rect.new(position, size(constraints))
  end

  private def size(constraints : CrymbleUI::BoxConstraints) : CrymbleUI::Size
    constraints.constrain(CrymbleUI::Size.new(@w * CrymbleUI::FontSizing.zoom_factor, 20.0))
  end

  def to_primitives(bounds : CrymbleUI::Rect) : Array(CrymbleUI::DrawPrimitive)
    [] of CrymbleUI::DrawPrimitive
  end
end

# `depth` + 1 padded rows, each holding a fixed leaf - measured once per plan of its row, so its count is how often
# that row planned - and, but the innermost, an Expanded holding the next row. Returns {the outermost row, every
# row's leaf, outermost first}.
private def fd_chain(depth : Int32) : {CrymbleUI::HStack, Array(FdLeaf)}
  root = CrymbleUI::HStack.new(spacing: 2.0, padding: 1.0)
  leaves = [] of FdLeaf
  row = root
  depth.times do
    leaves << FdLeaf.new
    row.add_child(leaves.last)
    exp = CrymbleUI::Expanded.new
    row.add_child(exp)
    inner = CrymbleUI::HStack.new(spacing: 2.0, padding: 1.0)
    exp.add_child(inner)
    row = inner
  end
  leaves << FdLeaf.new
  row.add_child(leaves.last)
  {root, leaves}
end

private def fd_unbounded : CrymbleUI::BoxConstraints
  CrymbleUI::BoxConstraints.loose(CrymbleUI::Size.new(Float64::INFINITY, 300.0))
end

describe "nested Expanded children on an unbounded main axis" do
  # Per layout: the outermost row's leaf is measured once; every deeper one twice - at the row's natural and at its
  # share (a question asked again at the same revision answers from its held answer: Widget#answer_query's memo).
  # Before the kept measures (each question re-planned): level k planned 3k + 1 times - quadratic in depth; before
  # the memo, 3 and 4.
  it "plan each level a constant number of times per layout, however deep (exact counts)" do
    (1..6).each do |depth|
      root, leaves = fd_chain(depth)
      root.layout(fd_unbounded, CrymbleUI::Vec2.zero)
      {depth, leaves.map(&.computes)}.should eq({depth, [1] + [2] * depth})
    end
  end

  # Per measure: every leaf once - its natural and its share are the same question for a leaf (before the memo: twice;
  # before the kept measures: level k k + 1 times)
  it "plan each level a constant number of times per measure, however deep (exact counts)" do
    (1..6).each do |depth|
      root, leaves = fd_chain(depth)
      root.measure(fd_unbounded)
      {depth, leaves.map(&.computes)}.should eq({depth, [1] * (depth + 1)})
    end
  end

  # The parent's question order: measure(c), then layout(c). The outermost row, never laid out before and in no
  # tree, registered nothing its measure read, so its first layout plans again (and registers); its plans ask each
  # stack below its natural and its share, which the measure just asked: two kept
  # answers serve the alternation (natural, share, natural, share), one would re-plan at every turn. What is left:
  # every inner row's own layout, and below the first its share at the tighter cross bound the layout plan above
  # asks.
  it "answer a layout at the bound just measured from the kept measures (exact counts)" do
    (1..6).each do |depth|
      root, leaves = fd_chain(depth)
      root.measure(fd_unbounded)
      before = leaves.map(&.computes)
      root.layout(fd_unbounded, CrymbleUI::Vec2.zero)
      {depth, leaves.map(&.computes).zip(before).map { |(a, b)| a - b }}.should eq({depth, [0] + [1] * depth})
    end
  end

  it "measure again after a change below marks layout, and after a zoom (the key's revision and epoch)" do
    root, leaves = fd_chain(4)
    width = root.measure(fd_unbounded).width
    leaves.last.w = 90.0
    root.measure(fd_unbounded).width.should eq(width + 50.0)
    root.layout(fd_unbounded, CrymbleUI::Vec2.zero)
    root.bounds.width.should eq(width + 50.0) # measured as laid out

    unzoomed = root.measure(fd_unbounded).width
    begin
      CrymbleUI::FontSizing.zoom_in
      root.measure(fd_unbounded).width.should be > unzoomed
      root.layout(fd_unbounded, CrymbleUI::Vec2.zero)
      root.bounds.width.should eq(root.measure(fd_unbounded).width)
    ensure
      CrymbleUI::FontSizing.reset_zoom
    end
  end
end
