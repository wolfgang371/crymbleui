require "../spec_helper"
require "../support/scroll_damage_support"
require "../../src/rendering/cache_validation"

# THE VALIDATOR ON A SCROLLVIEW'S DAMAGE LAYER (self-tests, cache_validation build - the cache-coherency gate). Once the
# content layer repaints damage (arc 2a), what the validator must still see: a recenter whose move did not happen,
# and a wrong margin pixel the composite brings into view on a step that runs NO pass (CODE 4 d: a skipped frame
# whose sample origin moved is validated read-only). The same fixtures with the real backend must flag nothing.
#
# Was RED on main where marked: there was no damage path for a ScrollView yet - no move to skip, and the texture path
# (since removed) repainted a card that entered (overwriting the wrong pixel before the validator read it).
{% if flag?(:cache_validation) %}
  # A layer backend whose copy_within does nothing: the recenter's move silently skipped
  class SvcNoMoveBackend < CrymbleUI::Testing::TestRenderBackend
    def copy_within(rect : CrymbleUI::Rect, dx : Int32, dy : Int32) : Nil
    end
  end

  class SvcNoMoveRenderer < CrymbleUI::Testing::TestRenderer
    def create_layer_backend(width : Int32, height : Int32) : CrymbleUI::RenderBackend
      SvcNoMoveBackend.new(width, height).tap { |backend| @layer_backends << backend }
    end
  end

  private def svc_flagged(fx : Svd::Fixture, since : Int32) : Int32
    CrymbleUI::CacheValidation.failures[since..].count { |f| f.layer_id == fx.layer.id }
  end

  # Paints a wrong pixel into the buffer inside card `index`, where the next 20 px step brings it into view; returns
  # the card
  private def svc_seed_margin(fx : Svd::Fixture, index : Int32) : Svd::Card
    card = fx.cards[index]
    viewport = fx.layer.bounds
    vb = card.viewport_bounds
    (vb.y >= viewport.bottom && vb.y < viewport.bottom + 20.0).should be_true # instrument: just below the viewport
    origin = fx.layer.content_rect
    b = card.absolute_bounds
    x = (b.x - origin.x - fx.layer.buffer_origin.x).to_i + 20
    y = (b.y - origin.y - fx.layer.buffer_origin.y).to_i + 4
    fx.backend.set_pixels(x, y, 6, 6, Array.new(36, Svd::RED))
    card
  end

  describe "the cache validator on a ScrollView's content layer (self-tests)" do
    before_each { CrymbleUI::CacheValidation.suite_gate = false } # self-tests: the failures are the point

    # Was RED on main: the recenter blit-shifted through widget textures (the texture path, since removed) and never
    # called copy_within, so a backend whose move did nothing changed nothing - and nothing was flagged
    it "flags the recenter frame when the layer backend's move does nothing" do
      fx = Svd.build(renderer: SvcNoMoveRenderer.new(Svd::W, Svd::H))
      fx.layer.backend.should be_a SvcNoMoveBackend # instrument: the content layer's buffer is the no-move one
      CrymbleUI::CacheValidation.clear_failures!
      validated = CrymbleUI::CacheValidation.validated[fx.layer.id]
      _, moved = Svd.until_recenter(fx, 0.0, -1.0)
      moved.y.should_not eq 0.0 # instrument: recentred
      CrymbleUI::CacheValidation.validated[fx.layer.id].should be > validated # instrument: the layer was validated
      svc_flagged(fx, 0).should be > 0, "the validator flagged nothing on the recenter whose move did nothing"
    end

    # GUARD (green on main): the same fixture with the real backend flags nothing
    it "flags nothing on the same recenters with the real backend (guard)" do
      fx = Svd.build
      CrymbleUI::CacheValidation.clear_failures!
      validated = CrymbleUI::CacheValidation.validated[fx.layer.id]
      2.times { Svd.until_recenter(fx, 0.0, -1.0) }
      CrymbleUI::CacheValidation.validated[fx.layer.id].should be > validated
      svc_flagged(fx, 0).should eq 0
    end

    # RED on main: the step runs a pass that re-renders the card entering the viewport into its texture and blits it
    # over the wrong pixel, so the validator reads a right buffer; once a step runs no pass, nothing repaints it and
    # the validator must flag it on that very frame
    it "flags a wrong margin pixel on the in-buffer step that scrolls onto it" do
      fx = Svd.build
      CrymbleUI::CacheValidation.clear_failures!
      origin = fx.layer.buffer_origin
      card = svc_seed_margin(fx, 6)
      fx.wheel(0.0, -1.0)
      fx.renderer.render_frame(fx.app)
      fx.layer.buffer_origin.should eq origin # instrument: in-buffer
      Svd.shown(fx).includes?(card).should be_true # instrument: the step brought the seeded card into view
      svc_flagged(fx, 0).should be > 0, "the validator flagged nothing on the step that scrolled onto the wrong pixel"
    end

    # GUARD (green on main): the same step with no wrong pixel flags nothing
    it "flags nothing on the same in-buffer steps with an untouched buffer (guard)" do
      fx = Svd.build
      CrymbleUI::CacheValidation.clear_failures!
      validated = CrymbleUI::CacheValidation.validated[fx.layer.id]
      3.times { fx.wheel(0.0, -1.0); fx.renderer.render_frame(fx.app) }
      CrymbleUI::CacheValidation.validated[fx.layer.id].should be > validated # instrument: validated (a pass, or CODE 4 d's skip check)
      svc_flagged(fx, 0).should eq 0
    end
  end
{% end %}
