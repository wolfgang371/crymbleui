require "../../spec_helper"
require "../../support/band_damage_support"

# GUARDS for the sticky bands on damage (arc 2c) - green on main, and must stay green once the bands repaint damage and
# slide: a click lands on the cell drawn under the pointer, on the sticky row, column and corner bands, after a scroll
# on each axis (the bands' cells hold the scroll in their bounds; hit-testing reads those bounds, the slide moves only
# pixels). The pixels are a fresh render's.
#
# Named guard in core (embrace): spec/gui/scrolled_header_drag_spec.cr - a header drag after a scroll lands where the
# header is drawn; it runs in core's spec/gui suite.

# Click points across each band (row band: 3 along x in its pinned rows; column band: 3 along y; corner: 3), and the
# active band cell whose painted rect holds each point
private def bg_targets(fx : Vmd::Fixture) : Array({String, CrymbleUI::Vec2, Tuple(Int32, Int32)})
  m = fx.matrix
  mabs = m.absolute_bounds
  out = [] of {String, CrymbleUI::Vec2, Tuple(Int32, Int32)}
  Vbd.bands(fx).each do |bn, l|
    b = l.bounds
    [0.3, 0.6, 0.9].each do |f|
      p = CrymbleUI::Vec2.new(b.x + b.width * f, b.y + b.height * (bn == "col" ? f : 0.75))
      hit = m.active_cells.find do |_, w|
        (rl = w.render_layer) && rl.same?(l) &&
          CrymbleUI::Rect.new(mabs.x + w.bounds.x, mabs.y + w.bounds.y, w.bounds.width, w.bounds.height).contains_point(p)
      end
      out << {bn, p, hit[0]} if hit
    end
  end
  out
end

describe "the sticky bands on damage: guards (arc 2c)" do
  {% for axis in [{"vertical", 0.0, -3.0}, {"horizontal", -3.0, 0.0}, {"diagonal", -2.0, -2.0}] %}
    # GUARD (green on main)
    it "lands a click on the band cell drawn under the pointer after a {{ axis[0].id }} scroll (row, column and corner bands)" do
      fx = Vmd.build(Vmd.sticky)
      m = fx.matrix
      fx.wheel({{ axis[1] }}, {{ axis[2] }})
      fx.frame
      m.scroll_offset.should_not eq CrymbleUI::Vec2.zero # instrument: it scrolled
      Vmd.fresh_diff(fx)[0].should eq 0
      targets = bg_targets(fx)
      targets.map(&.[0]).uniq.sort.should eq ["col", "corner", "row"] # instrument: a target on every band
      bad = [] of String
      targets.each do |(bn, p, want)|
        fx.app.handle_mouse_down(p)
        fx.app.handle_mouse_up(p)
        fx.frame
        bad << "#{bn} #{want} at #{p} -> #{m.cursor_rc}" unless m.cursor_rc == want
      end
      bad.should eq([] of String), "#{bad.size} of #{targets.size} clicks landed elsewhere: #{bad.join("; ")}"
    end
  {% end %}
end
