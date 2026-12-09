# CrymbleUI - Declarative GUI framework for Crystal
# Main entry point - require this file to use CrymbleUI

# Windows GUI-subsystem shim (opt-in via -Dgui). MUST be first: it redirects the
# std streams before anything else can write to a (non-existent) GUI console.
require "./platform/windows_gui"
require "./platform/sizeof_fold_guard" # a compile error for a type the compiler may size too early (crystal#17609)

# Core types and foundation
require "./core/types"
require "./core/gui_thread"
require "./core/fixed"
require "./core/theme"
require "./core/scheduler"
require "./core/input_log"
require "./core/diagnostics"
require "./core/widget"
require "./core/draggable"
require "./core/drop_target"
require "./core/app"

# Widgets
require "./widgets/text"
require "./widgets/button"
require "./widgets/window"
require "./widgets/window_panel"
require "./widgets/scroll_view"
require "./widgets/virtual_matrix"
require "./widgets/dir_browser"
require "./widgets/tree_node"
require "./widgets/tabs"

# Layout containers
require "./layout/vstack"
require "./layout/hstack"
require "./layout/flow"
require "./layout/decorated_container"
require "./layout/split_view"

# Rendering - the flavour's platform: SFML natively, the page's canvas in the web flavour (wasm32)
{% if flag?(:wasm32) %}
  require "./web/entry"
{% else %}
  require "./rendering/sfml_renderer"
{% end %}
require "./rendering/cache_validation"

# DSL and testing
require "./dsl/builder"
require "./widgets/dir_picker"
require "./widgets/file_dialog"

# Main module-level convenience method
module CrymbleUI
    VERSION = {{ `shards version "#{__DIR__}/.."`.chomp.stringify }}

    {% if flag?(:wasm32) %}
      @@renderer : WebRenderer? = nil
    {% else %}
      @@renderer : SFMLRenderer? = nil
    {% end %}

    # Access the renderer (for testing/debugging) - the flavour's own renderer class
    def self.renderer
        @@renderer
    end

    # Run an application with automatic renderer creation
    # Extracts window configuration from the app's build() method
    #
    # Usage:
    #   CrymbleUI.run(MyApp.new)
    def self.run(app : App)
        # The whole GUI - build_tree, the window's creation and the loop - on the GUI thread (src/core/gui_thread.cr):
        # GL contexts are current per OS thread, and the runtime moves a fiber blocked in a syscall to another one.
        # SFMLRenderer#run, called from there, finds itself on it and runs inline.
        on_gui_thread { run_gui(app) }
    end

    private def self.run_gui(app : App)
        # Build the widget tree
        app.build_tree

        # Get the root widget (should be a Window)
        root = app.root
        raise "App.build() must return a Window widget" unless root.is_a?(Window)

        # Extract window configuration
        window_widget = root.as(Window)

        # Create renderer with window settings
        {% if flag?(:wasm32) %}
          # The web flavour: the page drives the loop (src/web/entry.cr), so start it and return to the app's top level.
          renderer = @@renderer = WebRenderer.new(width: window_widget.width, height: window_widget.height,
            title: window_widget.title)
          renderer.start(app)
        {% else %}
          renderer = @@renderer = SFMLRenderer.new(
              width: window_widget.width,
              height: window_widget.height,
              title: window_widget.title
          )

          # Run the application
          renderer.run(app)
        {% end %}
    end
end
