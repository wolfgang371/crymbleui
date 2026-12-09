require "../../spec_helper"
require "../../support/matrix_damage_support"

# A VIRTUALMATRIX'S CONTENT LAYER REPAINTS DAMAGE (arc 2b; RENDERING_LAWS "A layer repaints damage"): its cells hold
# no textures; a wheel step that creates no cell and moves no ink runs NO pass (the composite samples the buffer at
# the new offset); a pass pairs each cell with its entry of the pass before by what it stands for - the {row, col} of
# its merged region's top-left (Widget#damage_key) - so it repaints only cells that entered or left plus the recenter
# strips; a new adapter instance is whole damage. Its chrome ScrollView's internal layer (it holds no widget) left
# the texture path (since removed) with it.
#
# Was RED on main, each for the stated reason: the content layer was on the texture path (cells held widget textures,
# a wheel step marked the layer and ran a pass, nothing was cleared by clear_region), the pairing key was the cell's
# index in the layer, and the chrome internal layer ran a texture pass on every step. Pixels against a fresh render
# are checked in each and were green on main.
#
# The bound's fixtures hold NO moving ink (SolidColorCell declares it); a cell the ink rule marks has no term in the
# denominator - ink_tie_spec's sweep guards those by pixels. c = 5 (Step 0: the measured per-step maximum 2.924, the
# compound diagonal recenter; handle pairing 3.889; index pairing unbounded). Mutation control, recorded with CODE:
# damage_key answering the index breaks the bound on these same steps.
C_BOUND = 5

# The content-layer key of `w` as the CODE's pairing store answers it: the canonical top-left of its merged region
private def md_canonical(m : CrymbleUI::VirtualMatrix, key : {Int32, Int32}) : UInt64
  tl = m.get_top_left_cell(key)
  (1_u64 << 63) | (tl[0].to_u64 << 32) | tl[1].to_u64
end

private def md_steps(fx : Vmd::Fixture, n : Int32, &step : Int32 -> Nil) : Array(Hash(String, Int64))
  (0...n).map { |i| Vmd.frame(fx) { step.call(i) } }
end

# Per step clear px <= c x denominator; the worst step named
private def md_bound!(name : String, steps : Array(Hash(String, Int64))) : Nil
  steps.sum { |s| s["swallowed"] }.should eq 0
  total = steps.sum { |s| s["content_clear_px"] }
  total.should be > 0, "#{name}: no damage pass cleared any pixel of the content buffer over #{steps.size} steps (no damage pass ran)"
  steps.each_with_index do |s, i|
    s["content_clear_px"].should be <= C_BOUND * s["denominator"],
      "#{name} step #{i + 1}: clear px #{s["content_clear_px"]} > #{C_BOUND} x #{s["denominator"]} (entered #{s["entered"]}, left #{s["left"]}, recentered #{s["recentered"]})"
  end
end

describe "a VirtualMatrix's content layer: cells entering on an in-buffer pass" do
  # The entering cells paint into the kept buffer (the step's pass is selective, not a clear): the pixels are a fresh
  # render's.
  it "a wheel step that enters cells on a non-cleared, in-buffer pass shows them as a fresh render" do
    fx = Vmd.build
    ledger = Vmd.frame(fx) { fx.wheel(0.0, -1.0) }
    ledger["swallowed"].should eq 0
    ledger["recentered"].should eq 0  # instrument: inside the buffer
    ledger["content_clears"].should eq 0 # instrument: not a cleared buffer
    ledger["new_buffer"].should eq 0
    ledger["entered"].should be > 0    # instrument: cells entered active_cells
    ledger["content_pass"].should eq 1 # a step that creates cells runs a pass, on either path
    Vmd.fresh_diff(fx)[0].should eq 0  # green on main
    fx.matrix.active_cells.size.should be > 0
  end
end

describe "a VirtualMatrix's content layer: the scroll-only gate" do
  # RED on main: every step marks the content layer (apply_scroll's mark_needs_render) and runs a pass - 20 of 20
  it "3-px wheel steps run a pass only on the steps that change cells, origin or ink" do
    fx = Vmd.build
    steps = md_steps(fx, 20) { fx.wheel(0.0, -0.1) }
    steps.sum { |s| s["swallowed"] }.should eq 0
    changing = steps.count { |s| s["entered"] + s["left"] + s["recentered"] + s["ink_changes"] + s["new_buffer"] > 0 }
    changing.should be > 0  # instrument: some steps change cells
    changing.should be < 20 # instrument: some steps change nothing but the offset
    steps.sum { |s| s["ink_changes"] }.should eq 0 # instrument: no ink moved (the fixture places none)
    Vmd.fresh_diff(fx)[0].should eq 0              # green on main
    still = steps.each_with_index.to_a.select { |(s, _)| s["entered"] + s["left"] + s["recentered"] + s["ink_changes"] + s["new_buffer"] == 0 }
    still.map { |(s, i)| {i + 1, s["content_pass"]} }.select { |(_, p)| p > 0 }.should eq([] of {Int32, Int64})
    steps.sum { |s| s["content_pass"] }.should eq changing
  end

  # A cell of zero size is a legal ACTIVE cell (a 0-height row): it must not read as "the cells were zeroed" (an
  # ancestor's collapse) and run the creation loop - and so a pass - on every step. 1-px steps inside the buffer.
  it "1-px wheel steps over zero-height rows run a pass only on the steps that change cells, origin or ink" do
    fx = Vmd.build(Vmd::Spec.new(200, 30, zero_rows: [3, 4, 9]))
    fx.matrix.active_cells.any? { |_, w| w.render_layer.same?(fx.layer) && w.bounds.height == 0.0 }.should be_true # instrument
    steps = md_steps(fx, 12) { fx.wheel(0.0, -1.0 / 30.0) }
    steps.sum { |s| s["swallowed"] }.should eq 0
    still = steps.each_with_index.to_a.select { |(s, _)| s["entered"] + s["left"] + s["recentered"] + s["ink_changes"] + s["new_buffer"] == 0 }
    still.size.should be > 0 # instrument: steps that change nothing but the offset
    Vmd.fresh_diff(fx)[0].should eq 0
    still.map { |(s, i)| {i + 1, s["content_pass"]} }.select { |(_, p)| p > 0 }.should eq([] of {Int32, Int64})
  end
end

describe "a VirtualMatrix's content layer: pairing by {row, col} (the c = 5 bound)" do
  {
    {"plain wheel", Vmd.plain(202), {-0.5, -1.0}, true},
    {"compound wheel", Vmd.compound, {-0.5, -1.0}, true},
    {"plain diagonal", Vmd.plain(202), {-1.0, -1.0}, false},
    {"compound diagonal", Vmd.compound, {-1.0, -1.0}, false},
  }.each do |(name, spec, (dx, dy), alternate)|
    # Was RED on main: clear_region cleared nothing on the texture path, since removed (it cleared whole or re-blitted)
    it "#{name}: per step, clear px <= #{C_BOUND} x (cells entered or left + recenter strips)" do
      fx = Vmd.build(spec)
      steps = md_steps(fx, 24) { |i| fx.wheel(alternate && i % 4 != 0 ? 0.0 : dx, dy) }
      steps.sum { |s| s["entered"] + s["left"] }.should be > 0 # instrument: cells came and went
      Vmd.fresh_diff(fx)[0].should eq 0                         # green on main
      md_bound!(name, steps)
    end
  end

  # RED on main: as above. A DSL rebuild (same adapter): the new matrix's cells pair with the old ones by {row, col}
  it "a DSL rebuild (same adapter) repaints within the bound, then a frame repaints nothing" do
    fx = Vmd.build(Vmd.compound)
    md_steps(fx, 6) { fx.wheel(0.0, -1.0) }
    old = fx.matrix
    rebuild = Vmd.frame(fx) { fx.app.rebuild }
    fx.matrix.same?(old).should be_false # instrument: a new matrix instance
    settle = Vmd.frame(fx) { }
    Vmd.fresh_diff(fx)[0].should eq 0 # green on main
    settle["content_clear_px"].should eq 0
    steps = md_steps(fx, 4) { fx.wheel(0.0, -1.0) } # and wheel steps after it pair as before
    md_bound!("rebuild", [rebuild] + steps)
  end

  # RED on main: the key is the cell's index in the layer (Widget#damage_key's default)
  it "every content cell's pairing key is its merged region's top-left {row, col} (0 store misses)" do
    fx = Vmd.build(Vmd.compound)
    md_steps(fx, 5) { fx.wheel(-0.5, -1.0) }
    m = fx.matrix
    widgets = fx.layer.widgets
    cells = m.active_cells.select { |_, w| w.render_layer.same?(fx.layer) }
    cells.size.should be > 0 # instrument
    misses = cells.select { |k, w| m.damage_key(w, widgets.index!(w)) != md_canonical(m, k) }
    misses.size.should eq(0), "#{misses.size} of #{cells.size} content cells keyed otherwise, e.g. #{misses.first_key?} -> #{misses.first_value?.try { |w| m.damage_key(w, widgets.index!(w)) }}"
  end

  # RED on main: the index key changes as cells enter and leave before it
  it "a merged cell keeps its key while its handle migrates" do
    spec = Vmd::Spec.new(200, 20, [{ {5, 2}, {40, 3} }] of Vmd::Merge)
    fx = Vmd.build(spec)
    m = fx.matrix
    handles = Set({Int32, Int32}).new
    keys = Set(UInt64).new
    30.times do
      Vmd.frame(fx) { fx.wheel(0.0, -0.5) } # 15 px
      cell = m.active_cells.find { |k, _| m.get_top_left_cell(k) == {5, 2} }
      next unless cell
      k, w = cell
      next unless w.render_layer.same?(fx.layer)
      handles << k
      keys << m.damage_key(w, fx.layer.widgets.index!(w))
    end
    handles.size.should be > 1 # instrument: the merged cell's handle moved
    Vmd.fresh_diff(fx)[0].should eq 0
    keys.should eq(Set{md_canonical(m, {5, 2})})
  end

  # RED on main: the adapter swap clears the layer whole (a layer clear) instead of whole damage by clear_region.
  # Pixels green on main: the new instance's colours everywhere.
  it "a new adapter instance on rebuild is whole damage" do
    fx = Vmd.build(Vmd.plain, new_adapter: true)
    md_steps(fx, 3) { fx.wheel(0.0, -1.0) }
    old = fx.adapter
    fx.adapter.seed = 1 # the next build's instance paints other colours
    ledger = Vmd.frame(fx) { fx.app.rebuild }
    fx.adapter.same?(old).should be_false # instrument: a new adapter instance
    fx.renderer.settle_rendering(fx.app)
    ledger["swallowed"].should eq 0
    Vmd.fresh_diff(fx)[0].should eq 0 # green on main
    visible = fx.layer.bounds.width.to_i64 * fx.layer.bounds.height.to_i64
    ledger["content_clear_px"].should be >= visible
  end
end

describe "a VirtualMatrix's chrome ScrollView: its internal layer" do
  # The chrome view's internal layer holds no widget: a matrix wheel step gives it nothing to repaint
  it "20 matrix wheel steps of 3 px run no pass on the chrome internal layer" do
    fx = Vmd.build
    fx.chrome_layer.widgets.should be_empty # instrument: it holds no widget
    steps = md_steps(fx, 20) { fx.wheel(0.0, -0.1) }
    Vmd.fresh_diff(fx)[0].should eq 0 # green on main
    steps.sum { |s| s["chrome_pass"] }.should eq 0
  end
end
