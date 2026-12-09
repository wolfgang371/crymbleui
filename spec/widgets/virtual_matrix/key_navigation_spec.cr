require "../../spec_helper"
require "../../../src/widgets/virtual_matrix"

# THE GRID'S NAVIGATION KEYS, every key with every modifier set, from the middle and from each corner of a grid that
# is not square (a row/column mix-up moves the wrong index). What each key does is written out here, independently of
# the matrix: an arrow steps its index by one, clamped to the grid, and Ctrl takes it to the edge; Alt+Left and
# Alt+Right are left to the shortcuts (history), Alt+Up and Alt+Down move; Home and End move the column to its first
# and last, Ctrl the row too; Tab steps the cell order (row by row, wrapping round), Shift+Tab back, and a Tab chord
# with Ctrl or Alt is no Tab. Shift changes nothing but Tab's way. The return value is whether the grid took the key.

private KN_ROWS = 7
private KN_COLS = 10

private def kn_expected(key : SF::Keyboard::Key, ctrl : Bool, shift : Bool, alt : Bool,
                        r : Int32, c : Int32) : {Bool, {Int32, Int32}}
  last_r, last_c = KN_ROWS - 1, KN_COLS - 1
  case key
  when .up?    then {true, {ctrl ? 0 : {r - 1, 0}.max, c}}
  when .down?  then {true, {ctrl ? last_r : {r + 1, last_r}.min, c}}
  when .left?  then alt ? {false, {r, c}} : {true, {r, ctrl ? 0 : {c - 1, 0}.max}}
  when .right? then alt ? {false, {r, c}} : {true, {r, ctrl ? last_c : {c + 1, last_c}.min}}
  when .home?  then {true, {ctrl ? 0 : r, 0}}
  when .end?   then {true, {ctrl ? last_r : r, last_c}}
  when .tab?
    return {false, {r, c}} if ctrl || alt
    flat = (r * KN_COLS + c + (shift ? -1 : 1)) % (KN_ROWS * KN_COLS)
    {true, {flat // KN_COLS, flat % KN_COLS}}
  else
    raise "not a navigation key: #{key}"
  end
end

private def kn_matrix : CrymbleUI::VirtualMatrix
  matrix = CrymbleUI::VirtualMatrix.new(rows: KN_ROWS, cols: KN_COLS, id: "key_nav")
  app = TestApp.new
  app.root_widget = matrix
  app.build_tree
  matrix.layout(CrymbleUI::BoxConstraints.tight(CrymbleUI::Size.new(400.0, 300.0)), CrymbleUI::Vec2.zero)
  matrix
end

private KN_STARTS = [{3, 4}, {0, 0}, {KN_ROWS - 1, KN_COLS - 1}, {0, KN_COLS - 1}, {KN_ROWS - 1, 0}]

describe "VirtualMatrix key navigation (every key, every modifier, middle and corners)" do
  {% for key in %w(Up Down Left Right Home End Tab) %}
    it "moves the cell cursor on {{key.id}} as written out, with each modifier set, from the middle and each corner" do
      matrix = kn_matrix
      key = SF::Keyboard::Key::{{key.id}}
      checked = 0
      KN_STARTS.each do |start|
        {false, true}.each do |ctrl|
          {false, true}.each do |shift|
            {false, true}.each do |alt|
              matrix.cursor_rc = start
              taken = matrix.on_key_down(key, ctrl, shift, alt)
              want_taken, want_rc = kn_expected(key, ctrl, shift, alt, *start)
              {taken, matrix.cursor_rc}.should eq({want_taken, want_rc}),
                "{{key.id}} ctrl=#{ctrl} shift=#{shift} alt=#{alt} from #{start}: got #{taken}, #{matrix.cursor_rc}"
              checked += 1
            end
          end
        end
      end
      checked.should eq(KN_STARTS.size * 8)
    end
  {% end %}

  # move_cursor is public: the same moves asked by name, Shift included (it changes nothing but Tab's way)
  it "moves by name as by key (move_cursor), for every direction with Ctrl and Shift" do
    matrix = kn_matrix
    [{:up, SF::Keyboard::Key::Up}, {:down, SF::Keyboard::Key::Down}, {:left, SF::Keyboard::Key::Left},
     {:right, SF::Keyboard::Key::Right}, {:home, SF::Keyboard::Key::Home}, {:end, SF::Keyboard::Key::End},
     {:tab, SF::Keyboard::Key::Tab}].each do |direction, key|
      KN_STARTS.each do |start|
        {false, true}.each do |ctrl|
          {false, true}.each do |shift|
            matrix.cursor_rc = start
            matrix.move_cursor(direction, ctrl, shift)
            # Tab by name ignores Ctrl (the key handler refuses the chord before it gets here)
            want = kn_expected(key, direction == :tab ? false : ctrl, shift, false, *start)[1]
            matrix.cursor_rc.should eq(want), "move_cursor(:#{direction}, #{ctrl}, #{shift}) from #{start}"
          end
        end
      end
    end
  end
end
