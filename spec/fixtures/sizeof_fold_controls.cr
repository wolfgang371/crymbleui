# What the guard must NOT flag (spec/platform/sizeof_fold_guard_spec.cr builds this with the guard, --no-codegen): a
# hazard type behind a Pointer or a Slice, a module whose includers are classes, a reopened stdlib type, a plain
# number, a module whose only other includer is a metaclass (a module that `extend`s it: a type id, as
# Random::Secure for Random) - and the stdlib's own instances of the pattern (Process::ExitError#args, not ours).
abstract struct SfcShape
end

struct SfcSquare < SfcShape
  @a = 1
end

module SfcOnlyClasses
end

class SfcIncluder
  include SfcOnlyClasses
end

module SfcExtended
end

module SfcExtender
  extend SfcExtended
end

class SfcExtendedHolder
  include SfcExtended

  def initialize(@e : SfcExtended)
  end
end

class SfcClean
  def initialize(@p : Pointer(SfcShape), @s : Slice(SfcShape), @o : SfcOnlyClasses, @n : Int32)
  end
end

class Hash(K, V)
  def sfc_reopened : Int32
    1
  end
end

SfcClean.new(Pointer(SfcShape).null, Slice(SfcShape).empty, SfcIncluder.new, 1)
{1 => 2}.sfc_reopened
SfcExtendedHolder.new(SfcExtender)
