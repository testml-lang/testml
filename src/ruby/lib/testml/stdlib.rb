# frozen_string_literal: true

module TestML
  class StdLib
    def initialize(blocks)
      @blocks = blocks
    end

    def ArgV
      ARGV
    end
    alias ARGV ArgV

    def Blocks
      @blocks.dup
    end

    def Bool(value = NONE)
      !FALSY.include?(value)
    end

    def Env
      ENV.to_h
    end

    def Error(message = "")
      Error.new(message)
    end

    def False
      false
    end

    def Lines(string)
      string.split("\n")
    end

    def None
      NONE
    end

    def Null
      nil
    end

    def Text(list)
      list.map { |line| "#{line}\n" }.join
    end

    def Throw(message = "")
      raise(Error.new(message))
    end

    def ToJSON(value = nil)
      format_json(value) + "\n"
    end

    def True
      true
    end

    def Block(label = nil)
      return yield if label.nil?
      @blocks.find { |block| block["Label"] == label }
    end

    def Count(list)
      raise ArgumentError, "Expected a TestML list" unless list.is_a?(Array)
      list.length
    end

    def FromJSON(json)
      raise ArgumentError, "FromJSON expects a string" unless json.is_a?(String)
      JSON.parse(json, max_nesting: JSON_MAX_NESTING)
    end

    def Cat(*values)
      Join(values.first.is_a?(Array) ? values.first : values, "")
    end

    def Join(list, separator = " ")
      raise ArgumentError, "Join expects a flat list" if list.any? { |item| item.is_a?(Array) }
      list.join(separator)
    end

    def Msg(error)
      case error
      when Error then error.payload
      when StandardError then error.message
      else raise NoMatchingPatternError, error
      end
    end

    def Regex(pattern, flags = "")
      raise ArgumentError, "Regex expects a string pattern and flags" unless pattern.is_a?(String) && flags.is_a?(String)
      raise ArgumentError, "Unknown TestML regex flags: #{flags}" unless /\A[imsx]*\z/.match?(flags)

      options = 0
      options |= Regexp::IGNORECASE if flags.include?("i")
      options |= Regexp::MULTILINE if flags.match?(/[ms]/)
      options |= Regexp::EXTENDED if flags.include?("x")
      Regexp.new(pattern, options)
    end

    def Split(string, separator = nil, limit = nil, *)
      separator = " " if separator.nil? || separator == ""
      string.split(separator, limit.nil? || limit == 0 ? -1 : limit)
    end

    def Sum(*values)
      (values.first.is_a?(Array) ? values.first : values).sum
    end

    def Type(object = NONE)
      case object
      when Array then "list"
      when Hash then "hash"
      when Numeric then "num"
      when NONE then "none"
      when NULL, nil then "null"
      when Function then "func"
      when Regexp then "regex"
      when Error then "error"
      when String then "str"
      when TrueClass, FalseClass then "bool"
      else "native"
      end
    end

    private

    def format_json(value, depth = 0)
      case value
      when Array, Hash
        raise JSON::NestingError, "JSON nesting too deep" if depth >= JSON_MAX_NESTING
        open, close = value.is_a?(Array) ? ["[", "]"] : ["{", "}"]
        return open + close if value.empty?

        indent = "  " * depth
        inner = indent + "  "
        entries = if value.is_a?(Array)
          value.map { |item| format_json(item, depth + 1) }
        else
          value.sort_by { |key, _| key.to_s }.map do |key, item|
            "#{JSON.generate(key.to_s)} : #{format_json(item, depth + 1)}"
          end
        end
        "#{open}\n#{inner}#{entries.join(",\n#{inner}")}\n#{indent}#{close}"
      when String, Numeric, true, false, nil then JSON.generate(value)
      else raise ArgumentError, "Cannot encode TestML type #{Type(value)} as JSON"
      end
    end
  end
end
