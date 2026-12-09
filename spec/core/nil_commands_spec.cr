require "../spec_helper"

# The commands an app's or crymble-ui's own callbacks end in are Nil - a proc ending in one is a Proc(Nil) itself,
# with no counter leaking out of it (and stored as a Proc(Nil), it needs no adapter in the web build: docs/WEB.md,
# "Procs"). Each is asked on its declared receiver type, which takes every override into account (an override
# without `: Nil` turns the answer back into a union).

class NilCommandsApp < CrymbleUI::App
  state count : Int32 = 0

  def build : CrymbleUI::Widget
    CrymbleUI::Text.new("")
  end
end

# The type of `call` on a receiver of type `type`, every override included - nothing runs.
private macro returns(type, call)
  typeof(Pointer({{type}}).null.value.{{call}})
end

describe "commands a callback ends in" do
  it "a state write: a proc ending in one is a Proc(Nil)" do
    app = NilCommandsApp.new
    typeof(-> { app.count = 1 }).should eq(Proc(Nil))
    returns(CrymbleUI::App, request_rebuild).should eq(Nil)
  end

  it "the widget and layer marks" do
    returns(CrymbleUI::Widget, mark_needs_layout).should eq(Nil)
    returns(CrymbleUI::Widget, mark_needs_render).should eq(Nil)
    returns(CrymbleUI::Layer, mark_needs_layout).should eq(Nil)
    returns(CrymbleUI::Layer, mark_needs_render).should eq(Nil)
  end

  it "a popup's collapse, and the zoom change" do
    returns(CrymbleUI::ComboBox, collapse).should eq(Nil)
    returns(CrymbleUI::MultiComboBox, collapse).should eq(Nil)
    returns(CrymbleUI::LayerRenderer, apply_zoom_change(nil)).should eq(Nil)
  end
end
