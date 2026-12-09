require "../spec_helper"

# A ScrollView's sticky BANDS: which exist for which extents, each band's z and kind, the order the view hands them
# out in (each_owned_layer: the bar layer, then the bands), where each lies (sticky_regions), a band dropped when its extent goes, and a
# raise marking every layer the view owns. A grid's chrome view is a view like this one (no content widget).

private def sb_view(row_h : Float64, col_w : Float64) : CrymbleUI::ScrollView
  sv = CrymbleUI::ScrollView.new(CrymbleUI::ScrollDirection::Both, id: "bands")
  sv.sticky_row_height = row_h
  sv.sticky_col_width = col_w
  sb_lay_out(sv)
  sv
end

private def sb_lay_out(sv : CrymbleUI::ScrollView) : Nil
  sv.mark_needs_layout
  sv.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(300.0, 200.0)), CrymbleUI::Vec2.zero)
end

# The bands: what each_owned_layer hands out after the bar layer
private def sb_bands(sv : CrymbleUI::ScrollView) : Array(CrymbleUI::Layer)
  owned = sb_owned(sv)
  owned.first.should be(sv.scrollbar_layer.not_nil!)
  owned[1..]
end

private def sb_owned(sv : CrymbleUI::ScrollView) : Array(CrymbleUI::Layer)
  owned = [] of CrymbleUI::Layer
  sv.each_owned_layer { |layer| owned << layer }
  owned
end

describe "ScrollView sticky bands" do
  it "has a row band alone for a sticky row extent: z 2, no viewport cache, the row region" do
    sv = sb_view(20.0, 0.0)
    row = sv.sticky_row_layer.not_nil!
    sv.sticky_col_layer.should be_nil
    sv.sticky_corner_layer.should be_nil
    row.z_index.should eq(CrymbleUI::ScrollView::STICKY_ROW_Z)
    row.viewport_cache.should be_false
    row.bounds.should eq(sv.sticky_regions[:row])
    sb_bands(sv).should eq([row])
    sb_owned(sv).should eq([sv.scrollbar_layer.not_nil!, row])
  end

  it "has a column band alone for a sticky column extent: z 3, no viewport cache, the column region" do
    sv = sb_view(0.0, 30.0)
    col = sv.sticky_col_layer.not_nil!
    sv.sticky_row_layer.should be_nil
    sv.sticky_corner_layer.should be_nil
    col.z_index.should eq(CrymbleUI::ScrollView::STICKY_COL_Z)
    col.viewport_cache.should be_false
    col.bounds.should eq(sv.sticky_regions[:col])
    sb_bands(sv).should eq([col])
  end

  it "has all three for both extents - row, column, corner, in that order, each at its z and region" do
    sv = sb_view(20.0, 30.0)
    row, col, corner = sv.sticky_row_layer.not_nil!, sv.sticky_col_layer.not_nil!, sv.sticky_corner_layer.not_nil!
    sb_bands(sv).should eq([row, col, corner])
    sb_owned(sv).should eq([sv.scrollbar_layer.not_nil!, row, col, corner])
    {row.z_index, col.z_index, corner.z_index}.should eq({CrymbleUI::ScrollView::STICKY_ROW_Z,
                                                          CrymbleUI::ScrollView::STICKY_COL_Z,
                                                          CrymbleUI::ScrollView::STICKY_CORNER_Z})
    corner.viewport_cache.should be_false
    corner.bounds.should eq(sv.sticky_regions[:corner])
    # The content layer under them caches its viewport; the bar layer above does not
    sv.content_layer.not_nil!.viewport_cache.should be_true
    sv.scrollbar_layer.not_nil!.viewport_cache.should be_false
    sv.scrollbar_layer.not_nil!.z_index.should eq(CrymbleUI::ScrollView::SCROLLBAR_Z)
  end

  it "has no band without an extent" do
    sv = sb_view(0.0, 0.0)
    sb_bands(sv).should be_empty
    sb_owned(sv).should eq([sv.scrollbar_layer.not_nil!])
  end

  it "keeps a band across layouts and drops it, out of the registry, when its extent goes" do
    sv = sb_view(20.0, 30.0)
    row, col, corner = sv.sticky_row_layer.not_nil!, sv.sticky_col_layer.not_nil!, sv.sticky_corner_layer.not_nil!
    sb_lay_out(sv)
    sb_bands(sv).should eq([row, col, corner]) # the same layers, not new ones

    sv.sticky_col_width = 0.0
    sb_lay_out(sv)
    sb_bands(sv).should eq([row])
    col.registered?.should be_false
    corner.registered?.should be_false
    row.registered?.should be_true

    sv.sticky_row_height = 0.0
    sb_lay_out(sv)
    sb_bands(sv).should be_empty
    row.registered?.should be_false
  end

  it "marks every layer it owns, the content layer too, when an ancestor is raised" do
    sv = sb_view(20.0, 30.0)
    layers = [sv.content_layer.not_nil!] + sb_owned(sv)
    layers.size.should eq(5)
    before = layers.map(&.render_rev)
    sv.on_ancestor_raised
    layers.map(&.render_rev).zip(before).each { |after, was| after.should be > was }
  end
end
