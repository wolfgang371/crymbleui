require "../spec_helper"
require "../../src/testing/scorecard_cli"

# THE NO-OP PLANT'S TYPES (src/testing/scorecard_plants.cr): --controls judges a non-target against the cross-binary
# noise of a no-op build, so that build must differ as a real change does - and a real change adds types. New types
# renumber Crystal's type ids (assigned depth-first, every class after its subclasses), and every `Widget+` dispatch
# tests the ids: the same calls cost other instructions. The proof across builds is tools/scorecard.sh --controls
# (the runner's `types`: the library's widget type ids - every one of them must differ between the default's and the
# no-op's build), which also runs this file under the flag; here, within one build, what makes it so. This file runs
# in every build:
#   crystal spec spec/testing/scorecard_plants_spec.cr                          # a normal build: nothing planted
#   crystal spec -Dscorecard_plant_noop spec/testing/scorecard_plants_spec.cr   # the no-op plant's types

describe "the scorecard's type numbering" do
  it "names the library's widget types by their type ids, sorted, the no-op plant's left out; a digest of them" do
    ids = CrymbleUI::Scorecard.type_ids
    ids.should contain({"CrymbleUI::Widget", CrymbleUI::Widget.crystal_instance_type_id})
    ids.should contain({"CrymbleUI::Button", CrymbleUI::Button.crystal_instance_type_id})
    ids.should contain({"CrymbleUI::ScrollView", CrymbleUI::ScrollView.crystal_instance_type_id})
    ids.should eq(ids.sort)
    ids.none? { |(name, _)| name.includes?("::Noop") }.should be_true
    ids.all? { |(name, _)| name.starts_with?("CrymbleUI::") }.should be_true
    CrymbleUI::Scorecard.type_digest.should match(/\A[0-9a-f]{16}\z/)
    CrymbleUI::Scorecard.type_digest.should eq(CrymbleUI::Scorecard.type_digest)
  end

  it "prints them as the runner's `types`: a line per type, its name and its id" do
    io = IO::Memory.new
    CrymbleUI::Scorecard::CLI.run(["types"], io, {} of String => CrymbleUI::Scorecard::CLI::Factory, {300, 200}).should eq(0)
    io.to_s.should eq(CrymbleUI::Scorecard.type_ids.map { |(name, id)| "#{name} #{id}\n" }.join)
  end

  {% if flag?(:scorecard_plant_noop) %}
    it "under the no-op plant: its types renumber the library's - a prelude generic's instance before every widget, widgets inside Widget's ids" do
      ids = CrymbleUI::Scorecard.type_ids.map(&.[1])
      # a new instance of a prelude generic (Array, Hash, Slice ...: the kind a real change adds) is numbered with its
      # generic, before the library's classes: every widget's id is one more than without it
      # (read through the plant's own property: this spec names no type the plant does not)
      typeof(CrymbleUI::Scorecard.noop_pairs).crystal_instance_type_id.should be < ids.min
      # widget subclasses inside the library's range, not after it: the ids above them move, and Widget+ gains targets
      widget = CrymbleUI::Scorecard::NoopWidget.crystal_instance_type_id
      text = CrymbleUI::Scorecard::NoopText.crystal_instance_type_id
      {widget, text}.each { |id| (ids.min < id < ids.max).should be_true }
      (text < CrymbleUI::Text.crystal_instance_type_id).should be_true # numbered within Text's own range
      {{ CrymbleUI::Scorecard::NoopText.ancestors.includes?(CrymbleUI::Scorecard::NoopMark) }}.should be_true # the module includer
      {{ CrymbleUI::Scorecard::NoopWidget.ancestors.includes?(CrymbleUI::Scorecard::NoopMark) }}.should be_true
    end
  {% else %}
    it "plants no type in a normal build" do
      {{ CrymbleUI::Scorecard.has_constant?("NoopWidget") }}.should be_false
      {{ CrymbleUI::Scorecard.has_constant?("NoopPair") }}.should be_false
    end
  {% end %}
end
