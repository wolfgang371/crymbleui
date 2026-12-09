module CrymbleUI
  # What a failed `assert` raises: the program is wrong (a broken invariant), never a refusal to the user.
  class InvariantViolation < Exception
  end
end

# Runtime assertion macro - always enabled, in every build alike (release too): an assert is a precondition
# Provides compile-time and runtime invariant checking with file:line info
# Usage: assert(condition, "error message")
macro assert(invariant, message = nil, f = __FILE__, l = __LINE__)
  {% if invariant %}
    if {{invariant}} # see https://github.com/crystal-lang/crystal/issues/13209
    else
      {% if message %}
        raise(::CrymbleUI::InvariantViolation.new("INVARIANT VIOLATION @" + {{f}} + ":{{l}}: " + {{message}}))
      {% else %}
        raise(::CrymbleUI::InvariantViolation.new("INVARIANT VIOLATION @" + {{f}} + ":{{l}}"))
      {% end %}
    end
  {% else %}
    {% if message %}
      raise(::CrymbleUI::InvariantViolation.new("INVARIANT VIOLATION @" + {{f}} + ":{{l}}: " + {{message}}))
    {% else %}
      raise(::CrymbleUI::InvariantViolation.new("INVARIANT VIOLATION @" + {{f}} + ":{{l}}"))
    {% end %}
  {% end %}
end
