require "../spec_helper"
require "file_utils"
require "../../src/testing/driver"
require "../../src/widgets/file_dialog"
require "../../src/widgets/dir_picker"

# A PATH TYPED OR PASTED INTO THE DIALOGS: the file dialog's filename field takes a path, and both dialogs have a
# "..." path entry beside the breadcrumb (Ctrl+L too; it opens empty, the folder's path as its placeholder). A folder
# moves the dialog there; a file moves to its folder and highlights it - never opens it; a folder that cannot be
# opened is refused as navigate refuses (File::Error, the dialog unmoved, the text kept). "/" and "\" separate on
# every OS; relative paths start at the dialog's folder; spaces and one pair of quotes around a path are not part of
# it; on POSIX a drive prefix stands for the root ("C:\Users\x" is "/Users/x"), on Windows it is kept.
# NOT covered here: the Windows reading of a drive prefix (its branch runs only on win32 - this host is Linux).

# dir/{sub/{deep/, c.embrace, c.txt}, a.embrace, link -> sub}
private def path_tree : String
  dir = File.tempname("file_dialog_path_spec")
  Dir.mkdir_p(File.join(dir, "sub", "deep"))
  File.write(File.join(dir, "sub", "c.embrace"), "c")
  File.write(File.join(dir, "sub", "c.txt"), "t")
  File.write(File.join(dir, "a.embrace"), "a")
  File.symlink(File.join(dir, "sub"), File.join(dir, "link"))
  File.realpath(dir)
end

private class PathDialogApp < CrymbleUI::App
  getter accepted = [] of String
  getter dialog : CrymbleUI::FileDialog

  def initialize(dir : String)
    super()
    @dialog = CrymbleUI::FileDialog.new("Load file...", "*.embrace", dir, id: "fd") { |path| @accepted << path }
  end

  def build : CrymbleUI::Widget
    window("Files", 1200, 800) do
      text("main", id: "main")
      file_dialog(@dialog) if @dialog.open?
    end
  end
end

private class PathPickerApp < CrymbleUI::App
  getter picked = [] of String
  getter picker : CrymbleUI::DirPicker

  def initialize(dir : String)
    super()
    @picker = CrymbleUI::DirPicker.new(dir, id: "dp") { |path| @picked << path }
  end

  def build : CrymbleUI::Widget
    window("Folders", 1200, 800) do
      dir_picker(@picker) if @picker.open?
    end
  end
end

private def keyboard_at : String?
  CrymbleUI::Widget.focus_manager.focused_widget.try(&.id)
end

# The filename field: `text` typed into it, then Enter
private def field_enter(ui, text : String) : Nil
  ui.press "Ctrl+A", on: "fd_filename"
  ui.type text
  ui.press "Enter"
end

describe "a path in the file dialog's filename field" do
  it "moves to a folder named by an absolute or relative path, either separator, a trailing one, or none" do
    dir = path_tree
    {File.join(dir, "sub"), "sub/deep", "sub\\deep\\", "sub", "link"}.each do |typed|
      app = PathDialogApp.new(dir)
      ui = CrymbleUI::Testing::Driver.new(app)
      field_enter(ui, typed)
      expected = typed.includes?("deep") ? File.join(dir, "sub", "deep") : File.join(dir, typed == "link" ? "link" : "sub")
      app.dialog.path.to_s.should eq(expected), "typed #{typed.inspect}"
      ui.text("fd_filename").should eq(""), "typed #{typed.inspect}: the field is cleared"
      app.accepted.should be_empty
    end
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "reads '..' and '.' as folders" do
    dir = path_tree
    app = PathDialogApp.new(File.join(dir, "sub"))
    ui = CrymbleUI::Testing::Driver.new(app)
    field_enter(ui, "..")
    app.dialog.path.to_s.should eq(dir)
    field_enter(ui, ".")
    app.dialog.path.to_s.should eq(dir)
    app.accepted.should be_empty
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "moves to a file's folder and highlights it - the next Enter opens it as listed" do
    dir = path_tree
    app = PathDialogApp.new(dir)
    ui = CrymbleUI::Testing::Driver.new(app)
    field_enter(ui, "sub/c.embrace")
    app.dialog.path.to_s.should eq(File.join(dir, "sub"))
    app.dialog.selected_name.should eq("c.embrace")
    ui.text("fd_filename").should eq("c.embrace")
    app.accepted.should be_empty # highlighted, not opened
    ui.press "Enter"
    app.accepted.should eq([File.join(dir, "sub", "c.embrace")])
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "moves to the folder of a file that is not there and leaves its name in the field, nothing highlighted" do
    dir = path_tree
    app = PathDialogApp.new(dir)
    ui = CrymbleUI::Testing::Driver.new(app)
    field_enter(ui, "sub/new")
    app.dialog.path.to_s.should eq(File.join(dir, "sub"))
    app.dialog.selected_name.should eq("")
    ui.text("fd_filename").should eq("new")
    app.accepted.should be_empty
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "refuses a folder that cannot be opened: File::Error, the dialog where it was, the field's text kept" do
    dir = path_tree
    {"missing/x", "missing/", "sub/c.embrace/"}.each do |typed|
      app = PathDialogApp.new(dir)
      ui = CrymbleUI::Testing::Driver.new(app)
      ui.press "Ctrl+A", on: "fd_filename"
      ui.type typed
      expect_raises(File::Error) { ui.press "Enter" }
      app.dialog.path.to_s.should eq(dir), "typed #{typed.inspect}"
      ui.text("fd_filename").should eq(typed)
      ui.present?("fd").should be_true
    end
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "reads a path in quotes or with spaces around it as the path (Explorer's 'Copy as path')" do
    dir = path_tree
    [%("#{File.join(dir, "sub")}"), "  sub/deep  ", "'sub'"].each do |typed|
      app = PathDialogApp.new(dir)
      ui = CrymbleUI::Testing::Driver.new(app)
      field_enter(ui, typed)
      expected = typed.includes?("deep") ? File.join(dir, "sub", "deep") : File.join(dir, "sub")
      app.dialog.path.to_s.should eq(expected), "typed #{typed.inspect}"
    end
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "reads '~' as the home folder" do
    dir = path_tree
    app = PathDialogApp.new(dir)
    ui = CrymbleUI::Testing::Driver.new(app)
    field_enter(ui, "~/")
    app.dialog.path.should eq(Path.home)
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  {% unless flag?(:win32) %}
    it "drops a drive prefix on POSIX: it stands for the root" do
      dir = path_tree
      app = PathDialogApp.new(dir)
      ui = CrymbleUI::Testing::Driver.new(app)
      field_enter(ui, "C:" + File.join(dir, "sub").gsub('/', '\\'))
      app.dialog.path.to_s.should eq(File.join(dir, "sub"))
      ui.click "fd_goto"
      ui.type "C:"
      ui.press "Enter"
      app.dialog.path.to_s.should eq("/")
      ui.click "fd_goto"
      ui.type "C:" + dir.lchop('/')
      ui.press "Enter"
      app.dialog.path.to_s.should eq(dir) # "C:foo" is "/foo"
    ensure
      FileUtils.rm_rf(dir) if dir
    end
  {% else %}
    it "keeps a drive prefix on Windows" do
      dir = path_tree
      app = PathDialogApp.new(dir)
      ui = CrymbleUI::Testing::Driver.new(app)
      field_enter(ui, File.join(dir, "sub").gsub('/', '\\'))
      app.dialog.path.to_s.downcase.should eq(File.join(dir, "sub").gsub('/', '\\').downcase)
    ensure
      FileUtils.rm_rf(dir) if dir
    end
  {% end %}
end

describe "the '...' path entry of the file dialog" do
  it "opens empty from '...', from Ctrl+L in the filename field and in the grid, the keyboard in it; Escape closes it" do
    dir = path_tree
    app = PathDialogApp.new(dir)
    ui = CrymbleUI::Testing::Driver.new(app)
    ui.click "fd_goto"
    keyboard_at.should eq("fd_goto_field")
    ui.text("fd_goto_field").should eq("") # empty: a paste is the whole path (the folder shows as its placeholder)
    ui.press "Escape"
    ui.present?("fd_goto_field").should be_false
    ui.present?("fd").should be_true # Escape closed the entry, not the dialog
    ui.press "Ctrl+L", on: "fd_filename"
    keyboard_at.should eq("fd_goto_field")
    ui.press "Ctrl+L", on: "fd_files" # open already, the keyboard elsewhere: back in the entry
    keyboard_at.should eq("fd_goto_field")
    ui.press "Escape"
    keyboard_at.should eq("fd_filename") # after the entry: the filename field
    ui.press "Ctrl+L", on: "fd_files"
    keyboard_at.should eq("fd_goto_field")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "goes where a pasted path says" do
    dir = path_tree
    app = PathDialogApp.new(dir)
    ui = CrymbleUI::Testing::Driver.new(app)
    ui.press "Ctrl+L", on: "fd_filename"
    CrymbleUI::Widget.clipboard.text = File.join(dir, "sub", "deep")
    ui.press "Ctrl+V"
    ui.press "Enter"
    app.dialog.path.to_s.should eq(File.join(dir, "sub", "deep"))
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "goes to a folder, closes, and hands the keyboard to the filename field" do
    dir = path_tree
    app = PathDialogApp.new(dir)
    ui = CrymbleUI::Testing::Driver.new(app)
    ui.click "fd_goto"
    ui.type File.join(dir, "sub", "deep")
    ui.press "Enter"
    app.dialog.path.to_s.should eq(File.join(dir, "sub", "deep"))
    ui.present?("fd_goto_field").should be_false
    keyboard_at.should eq("fd_filename")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "goes to a file's folder, highlights it and names it in the filename field" do
    dir = path_tree
    app = PathDialogApp.new(dir)
    ui = CrymbleUI::Testing::Driver.new(app)
    ui.click "fd_goto"
    ui.type %(  "sub\\c.embrace" )
    ui.press "Enter"
    app.dialog.path.to_s.should eq(File.join(dir, "sub"))
    app.dialog.selected_name.should eq("c.embrace")
    ui.text("fd_filename").should eq("c.embrace")
    app.accepted.should be_empty
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "stays open with its text when refused, and an empty Enter closes it without moving" do
    dir = path_tree
    app = PathDialogApp.new(dir)
    ui = CrymbleUI::Testing::Driver.new(app)
    ui.click "fd_goto"
    ui.type "missing/"
    expect_raises(File::Error) { ui.press "Enter" }
    ui.text("fd_goto_field").should eq("missing/")
    keyboard_at.should eq("fd_goto_field") # refused: the keyboard stays to correct it
    app.dialog.path.to_s.should eq(dir)
    ui.press "Ctrl+A", on: "fd_goto_field"
    ui.press "Backspace"
    ui.press "Enter"
    ui.present?("fd_goto_field").should be_false
    app.dialog.path.to_s.should eq(dir)
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "takes the typed path, not the highlighted row" do
    dir = path_tree
    app = PathDialogApp.new(dir)
    ui = CrymbleUI::Testing::Driver.new(app)
    ui.select_file "fd_files", "sub"
    ui.click "fd_goto"
    ui.type File.join(dir, "sub", "deep")
    ui.press "Enter"
    app.dialog.path.to_s.should eq(File.join(dir, "sub", "deep"))
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "is closed when the dialog opens again" do
    dir = path_tree
    app = PathDialogApp.new(dir)
    ui = CrymbleUI::Testing::Driver.new(app)
    ui.click "fd_goto"
    app.dialog.close
    app.dialog.open
    app.request_rebuild
    ui.settle
    ui.present?("fd_goto_field").should be_false
    ui.present?("fd_goto").should be_true
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end

describe "the '...' path entry of the folder dialog" do
  it "goes to a folder, or to a file's folder, and hands the keyboard to the grid" do
    dir = path_tree
    app = PathPickerApp.new(dir)
    ui = CrymbleUI::Testing::Driver.new(app)
    ui.click "dp_goto"
    ui.type "sub/deep"
    ui.press "Enter"
    app.picker.path.to_s.should eq(File.join(dir, "sub", "deep"))
    keyboard_at.should eq("dp_files")
    ui.press "Ctrl+L"
    ui.type File.join(dir, "sub", "c.txt")
    ui.press "Enter"
    app.picker.path.to_s.should eq(File.join(dir, "sub"))
    app.picked.should be_empty
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
