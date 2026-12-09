require "spec"
require "../../tools/spec_assertions"

# EVERY EXAMPLE ASSERTS (tools/spec_assertions.cr): no example of the spec code passes without holding an assertion,
# directly or through a spec-side helper. The fixtures plant one example per shape, each beside the twin it differs
# from, and the refusal of a file the reader cannot read.

private def sa_findings(text : String) : Array(String)
  SpecAssertions.findings({"spec/planted_spec.cr" => text}).map(&.to_s)
end

private def sa_example(body : String) : String
  %(it "planted" do\n#{body}\nend\n)
end

private def sa_def(signature : String, body : String = "") : String
  %(def #{signature}\n#{body}\nend\n)
end

# A macro tag built here, so this file's own text holds none
private def sa_tag(body : String) : String
  "{" + "% #{body} %}"
end

describe SpecAssertions do
  describe "an example with an assertion passes" do
    {
      "an expectation"                    => sa_example("x.should eq 1"),
      "a negated expectation"             => sa_example("x.should_not be_nil"),
      "an expected raise"                 => sa_example("expect_raises(Exception) { go }"),
      "a fail"                            => sa_example(%(fail "broken" unless ok)),
      "a raise"                           => sa_example(%(raise "broken" unless ok)),
      "a check named so, on a receiver"   => sa_example("Validation.assert_clean!"),
      "an assertion in a block or a proc" => sa_example("items.each { |i| f = -> { i.should eq 1 } }\nf"),
      "an assertion its path may skip"    => sa_example("next unless ok\nx.should eq 1"),
      "a helper that asserts"             => sa_def("check(x)", "x.should eq 1") + sa_example("check(1)"),
      "a helper through another"          => "private " + sa_def("outer(x)", "inner(x)") + sa_def("inner(x)", %(fail "x" if x)) +
                                             sa_example("outer(1)"),
      "a local proc that asserts"         => "at_limit = ->(x : Int32) { x.should eq 1 }\n" + sa_example("at_limit.call(1)"),
    }.each do |what, text|
      it "passes #{what}" do
        sa_findings(text).should eq([] of String)
      end
    end
  end

  describe "an example without one is a finding" do
    {
      "no call at all"                        => sa_example("x = 1"),
      "calls that assert nothing"             => sa_example("app.click(button)\nrenderer.settle"),
      "a helper that asserts nothing"         => sa_def("build") + sa_example("build"),
      "a helper's name on a receiver"         => sa_def("check(x)", "x.should eq 1") + sa_example("renderer.check(1)"),
      "a helper's name one body of it shares" => sa_def("build(x)", "x.should eq 1") + "class Fake\n" + sa_def("build(x)") +
                                                 "end\n" + sa_example("build(1)"),
      "a helper that only refuses its input"  => sa_def("build(x)", "raise ArgumentError.new unless x") + sa_example("build(1)"),
      "a variable read named like a helper"   => sa_def("pixel(x)", "x.should eq 1") +
                                                 sa_example("#{sa_tag("begin")}\npixel = 1\n#{sa_tag("end")}\nuse(pixel)"),
      "a proc that asserts nothing"           => "at_limit = ->(x : Int32) { x + 1 }\n" + sa_example("at_limit.call(1)"),
      "an assertion only a macro block holds" => sa_example("#{sa_tag("begin")}\nx.should eq 1\n#{sa_tag("end")}"),
    }.each do |what, text|
      it "flags #{what}" do
        line = text.lines.index!(&.starts_with?("it ")) + 1
        sa_findings(text).should eq([%(spec/planted_spec.cr:#{line}: asserts nothing: "planted")])
      end
    end

    it "refuses a file it cannot read" do
      found = sa_findings(sa_example(sa_tag("if flag?(:a)")))
      found.should eq(["spec/planted_spec.cr:0: cannot judge: spec/planted_spec.cr: unclosed `#{sa_tag("if flag?(:a)")}`"])
    end
  end

  describe "this repository" do
    it "has no example that asserts nothing" do
      SpecAssertions.findings_in(File.expand_path("../..", __DIR__)).map(&.to_s).should eq([] of String)
    end
  end
end
