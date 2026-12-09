require "spec"

# EVERY APP A TEST RENDERER RENDERED IS RELEASED BEFORE THE NEXT EXAMPLE, one require for every suite that uses
# crymble-ui's testing code: `require "crymble-ui/testing/app_release_spec_hooks"` (crymble-ui's and core's
# spec_helpers). A discarded app is otherwise never released: its widgets stay dependents of the global theme and zoom
# Sources, its layers stay registered, and the suite's memory grows with every app it built (core's gui binary reached
# ~14 GB). Consequence for spec authors: an app, and its renderer, is done with when its example ends.
#
# The before_each registers HERE, at the require - its place in a spec_helper is its place among that file's hooks
# (crymble-ui's must come before its Layer.clear_registry: the release reads the registry, and after a hook that clears
# focus, if the suite keeps one: blur runs on a live tree). Its body is GUI only where
# the program has a TestRenderer: the check expands when the method is typed, after the whole program, so a binary with
# no TestRenderer (an app's model specs) gets an empty body and requires nothing of the GUI.
module CrymbleUI
  module Testing
    module AppReleaseHooks
      def self.before_example : Nil
        {% if @top_level.has_constant?("CrymbleUI") && @top_level.constant("CrymbleUI").has_constant?("Testing") &&
                @top_level.constant("CrymbleUI").constant("Testing").has_constant?("TestRenderer") %}
          CrymbleUI::Testing::TestRenderer.release_rendered_apps
          CrymbleUI::LayerRenderer.painted_widgets.clear # its widgets reach their app and model: the last example's are not kept
          CrymbleUI::Testing::TestRenderer.rendered_apps ||= [] of CrymbleUI::App # armed before the first example's apps
        {% end %}
      end
    end
  end
end

Spec.before_each { CrymbleUI::Testing::AppReleaseHooks.before_example }
