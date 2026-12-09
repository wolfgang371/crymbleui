require "../spec_helper"

# A widget that builds its children with the DSL may open them with `popup`: the popup is the widget's child,
# like any block builder's, whether or not something else came first.
private class PopupFirstWidget < CrymbleUI::VStack
  def build
    popup(x: 20.0, y: 20.0, id: "first_popup") { text("in the popup", id: "popup_text") }
    text("after the popup", id: "after_text")
  end
end

private class PopupFirstApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("W", 400, 300) do
      widget(PopupFirstWidget.new(id: "host"))
    end
  end
end

describe "a widget's DSL build that opens with popup" do
  it "keeps the popup: it is the widget's child and shows its content" do
    app = PopupFirstApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    renderer.settle_rendering(app)
    popup = app.find("first_popup")
    popup.should_not be_nil, "the popup was dropped"
    popup.not_nil!.parent.should be(app.find("host"))
    assert_rendered(app.find("popup_text").not_nil!)
    assert_rendered(app.find("after_text").not_nil!)
  end
end

# The same holds for every builder that pushes its container before it joins one: `window` never joins (it is a root),
# and a widget's build that opens with one is still its own container for what follows.
private class WindowFirstWidget < CrymbleUI::VStack
  def build
    window("inner", 100, 100) { text("in the inner window", id: "inner_text") }
    text("after the window", id: "after_window_text")
  end
end

private class WindowFirstApp < CrymbleUI::App
  def build : CrymbleUI::Widget
    window("W", 400, 300) do
      widget(WindowFirstWidget.new(id: "window_host"))
    end
  end
end

describe "a widget's DSL build that opens with a builder pushing before it joins (window)" do
  it "keeps the widget the container of what follows the block" do
    app = WindowFirstApp.new
    app.build_tree
    renderer = CrymbleUI::Testing::TestRenderer.new(400, 300)
    renderer.settle_rendering(app)
    after = app.find("after_window_text")
    after.should_not be_nil, "the text after the window was dropped"
    after.not_nil!.parent.should be(app.find("window_host"))
    assert_rendered(after.not_nil!)
  end
end
