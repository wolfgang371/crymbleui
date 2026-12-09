# Every way an instance variable can hold, by value, a type whose size the compiler may fix too early - each must be
# named by the guard (spec/platform/sizeof_fold_guard_spec.cr builds this with the guard, --no-codegen).
module SfgIface(T)
  abstract def go : Int32
end

struct SfgImpl(T, U)
  include SfgIface(U)

  def initialize(@c : Int32)
  end

  def go : Int32
    @c
  end
end

module SfgM1
end

module SfgM2
  include SfgM1
end

struct SfgViaModule
  include SfgM2
  @z = 1
end

abstract struct SfgShape
end

struct SfgSquare < SfgShape
  @a = 1
end

struct SfgPlain
  @m : SfgM1 = SfgViaModule.new
end

class SfgGenericModule(T)
  def initialize(@c : SfgIface(T))
  end
end

class SfgUnion
  def initialize(@u : SfgShape | Int32)
  end
end

class SfgTuples
  def initialize(@t : {Int32, SfgShape}, @nt : NamedTuple(a: SfgM1))
  end
end

class SfgRange
  def initialize(@r : Range(SfgPlain, Int32))
  end
end

class SfgStatic
  @sa = StaticArray(SfgPlain, 2).new(SfgPlain.new)
end

class SfgThroughModule
  def initialize(@m : SfgM1)
  end
end

class SfgOfT(T)
  def initialize(@v : T)
  end
end

class SfgBase
end

class SfgMethodless < SfgBase
  @x : SfgShape = SfgSquare.new
end

SfgGenericModule(String).new(SfgImpl(Int32, String).new(1))
SfgUnion.new(1)
SfgTuples.new({1, SfgSquare.new}, {a: SfgViaModule.new})
SfgRange.new(SfgPlain.new..1)
SfgStatic.new
SfgThroughModule.new(SfgViaModule.new)
SfgOfT(SfgPlain).new(SfgPlain.new)
SfgMethodless.new
