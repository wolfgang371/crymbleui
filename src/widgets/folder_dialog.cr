require "./folder_browser"

module CrymbleUI
  # A FolderBrowser shown as a dialog panel: what DirPicker and FileDialog share - identity,
  # open/close, where the keyboard starts, and the closing row (New folder, Ok, Cancel). Each adds
  # its own rows above that (see folder_dialog_panel) and says what Ok does.
  abstract class FolderDialog < FolderBrowser
    getter id : String
    property title : String
    getter? open : Bool = true
    # Where the keyboard starts: the list (true; what the arrow keys walk) or the dialog's text field.
    property focus_list : Bool = true
    # The "..." path entry (Ctrl+L): what is typed in it, and whether it is open.
    getter goto_source = Source(String).new("")
    getter? goto_open : Bool = false
    # Where the keyboard goes at the next build: the entry (it opened) or back to the dialog (it closed).
    enum Refocus
      Entry
      Dialog
    end
    property refocus : Refocus? = nil

    def initialize(start : String | Path, @id : String, @title : String)
      super(start)
    end

    # Ok: hand the result over (and close).
    abstract def confirm : Nil
    # Ok's label.
    abstract def confirm_label : String
    # The name "New folder" makes (from the dialog's text field).
    abstract def new_folder_name : String

    def make_new_folder : Nil
      create_folder(new_folder_name)
    end

    # Whether Ok has something to hand over (FileDialog: a name). Ok is greyed while not.
    def can_confirm? : Bool
      true
    end

    # Enter with no row: Ok.
    def activate_nothing : Nil
      confirm
    end

    # Where a typed path leads, for this dialog (its field's Enter / Ok, the "..." entry's Enter).
    abstract def enter_typed(text : String) : Nil

    # The "..." entry opens empty (the folder's path is its placeholder: a paste is the whole path), the keyboard in it.
    def open_goto : Nil
      @goto_open = true
      @refocus = Refocus::Entry
    end

    def close_goto : Nil
      @goto_open = false
      @goto_source.set("")
      @refocus = Refocus::Dialog
    end

    # The entry's Enter: where its text leads, then closed - or, refused (raises), open with its text. Empty: closed.
    def enter_goto : Nil
      text = @goto_source.get
      enter_typed(text) unless text.empty?
      close_goto
    end

    # Show it again, re-read, nothing highlighted - at its folder, or, if that has vanished since, at the nearest
    # ancestor that still opens (above the drives, on Windows, when none does). Never reports: the folder is gone.
    def open : Nil
      @open = true
      @last_click_file = nil
      @focused_once = false
      @goto_open = false
      @goto_source.set("")
      @refocus = nil
      here = @path
      loop do
        move_to(here)
        break
      rescue File::Error
        here = here.parent == here ? Path.new : here.parent
      end
    end

    def close : Nil
      @open = false
    end
  end

  module DSL
    module BuilderMethods
      # The panel every FolderDialog shares. Ids: "<id>" (panel), "<id>_path_<i>" (path buttons), "<id>_goto"
      # (the "..." after them: a path entry), "<id>_goto_field" (the entry, in the breadcrumb's place while open),
      # "<id>_drv_<i>" (drives, Windows), "<id>_files" (the grid), "<id>_new_folder", "<id>_ok",
      # "<id>_cancel". Ctrl+L opens the entry too. Escape closes the entry when it is open, else the dialog; Enter in
      # the entry goes where it says (enter_goto), else acts on the grid's cursor row, else the selection, else
      # Ok (folder_grid_enter). After the entry, the keyboard goes to the dialog's field, else the grid.
      #
      # The block builds the dialog's own rows, between the grid and the closing row, and returns
      # the widget to type into, if any: it gets the keyboard on opening unless `focus_list`.
      private def folder_dialog_panel(dialog : FolderDialog, x : Float64, y : Float64, width : Float64, height : Float64,
                                      &rows : -> Widget?) : WindowPanel
        id = dialog.id
        window_panel(dialog.title, x: x, y: y, width: width, height: height, id: id) do
          on_closed { dialog.close; rebuild_app }
          register_shortcut("Escape") { dialog.goto_open? ? dialog.close_goto : dialog.close; rebuild_app }
          register_shortcut("Ctrl+L") { dialog.open_goto; rebuild_app }
          register_shortcut("Enter") do
            entry = Widget.app?.try(&.find("#{id}_goto_field"))
            if dialog.goto_open? && entry && Widget.focus_manager?.try(&.focused?(entry))
              rebuilding { dialog.enter_goto }
            else
              folder_grid_enter(dialog, "#{id}_files")
            end
          end
          vstack(spacing: 5.0, padding: 8.0) do
            goto_field : Widget? = nil
            if dialog.goto_open?
              goto_field = text_input(id: "#{id}_goto_field", placeholder: dialog.path.to_s, bind: dialog.goto_source)
            else
              flow(hspacing: 1.0, vspacing: 2.0) do
                parts = dialog.path.parts
                parts.each_with_index do |part, i|
                  button(part, padding: 2.0, id: "#{id}_path_#{i}") { rebuilding { dialog.navigate_to_part(i + 1) } }
                  # read as a path - but no "/" after the anchor (the root "/", "C:\\"), which ends in a separator
                  text("/") unless i == 0 || i == parts.size - 1
                end
                button("...", padding: 2.0, id: "#{id}_goto") { dialog.open_goto; rebuild_app }
              end
            end
            drives = dialog.drives
            unless drives.empty?
              hstack(spacing: 1.0) do
                drives.each_with_index do |drv, i|
                  button(drv, padding: 2.0, id: "#{id}_drv_#{i}") { rebuilding { dialog.goto(drv) } }
                end
              end
            end
            grid : Widget? = nil
            expanded { grid = folder_grid(dialog, "#{id}_files", focus: false) }
            field = rows.call
            hstack(spacing: 10.0) do
              button("New folder", id: "#{id}_new_folder") { rebuilding { dialog.make_new_folder } }
              spacer
              ok = button(dialog.confirm_label, id: "#{id}_ok") { rebuilding { dialog.confirm } }
              ok.enabled = dialog.can_confirm?
              button("Cancel", id: "#{id}_cancel") { dialog.close; rebuild_app }
            end
            if refocus = dialog.refocus
              dialog.refocus = nil
              (refocus.entry? ? goto_field : (field || grid)).try &.request_focus
            elsif !dialog.focused_once
              dialog.focused_once = true
              (dialog.focus_list || field.nil? ? grid : field).try &.request_focus
            end
          end
        end
      end
    end
  end
end
