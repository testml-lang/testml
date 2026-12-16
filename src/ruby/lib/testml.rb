# frozen_string_literal: true

require "json"
require_relative "testml/stdlib"

module TestML
  JSON_MAX_NESTING = 512

  def self.run(filepath)
    json = JSON.parse(File.read(filepath, encoding: "UTF-8"), max_nesting: JSON_MAX_NESTING)
    raise "Unsupported TestML version: #{json["testml"]}" if json["testml"] != "0.3.0"

    runner = Runner.new(Index.new, json.dig("bridge", "ruby"), ENV.fetch("TESTML_FILE", filepath))
    runner.run(json["code"], json["data"])
    runner.finish
  end

  class Index
    def initialize
      @value = 0
    end

    def succ!
      @value = @value.succ
    end

    def to_s
      "#{@value}"
    end
  end

  # A bridge can explicitly return Null. An ordinary nil return means None.
  NULL = Object.new
  NONE = Object.new
  FALSY = [nil, false, NONE, NULL].freeze

  class Function
    attr_reader :params, :body

    def initialize(params, body)
      @params = params
      @body = body
    end
  end

  class Error < StandardError
    attr_reader :payload

    def initialize(payload = "")
      @payload = payload
      super(payload.to_s)
    end
  end

  class Bridge
  end

  class Runner
    def initialize(index, bridge_body, filepath)
      @index = index
      @vars = {}
      @bridge_body = bridge_body
      @filepath = filepath
      @bridge = nil
      @plan_emitted = false
      @warned_only = false
    end

    def run(exprs, blocks)
      @blocks = blocks || []
      @stdlib = StdLib.new(@blocks)
      exprs.each { |expr| compile(expr, nil) }
    end

    def finish
      tap_line "1..#{@index}" unless @plan_emitted
    end

    private

    def tap_line(line)
      $stdout.puts(line)
      $stdout.flush
    end

    def emit_explicit_plan
      plan = @vars["Plan"]
      case plan
      when *FALSY, 0, "", "0" then return
      when true then plan = 1
      end

      tap_line "1..#{plan}"
      @plan_emitted = true
    end

    def bridge
      @bridge ||=
        if @bridge_body.to_s.empty?
          project_bridge.new
        else
          klass = Class.new(Bridge)
          klass.class_eval(@bridge_body, @filepath)
          klass.new
        end
    end

    def project_bridge
      feature = ENV["TESTML_BRIDGE"]
      if feature.to_s.empty?
        feature = "testml-bridge.rb"
        return Bridge unless $LOAD_PATH.any? { |path| File.file?(File.join(path, feature)) }
      end
      require feature
      defined?(::TestMLBridge) ? ::TestMLBridge : Bridge
    end

    def join_label(block_label, template)
      return block_label if FALSY.include?(template) || template == ""
      template.to_s.gsub(/\A\+|\+\z|\{\+\}/) { block_label }
    end

    def point_value(name, env)
      env && env.key?(name) ? compile(env[name], env) : NONE
    end

    def interpolation_text(value)
      case value
      when Array, Hash
        JSON.generate(value, max_nesting: JSON_MAX_NESTING)
      when Regexp
        value.source
      when true
        "1"
      when false
        "0"
      when NULL, NONE
        ""
      else
        value.to_s
      end
    end

    def interpolate(string, env)
      @vars["File"] = ENV["TESTML_FILEVAR"]

      string
        .gsub(/\{([\w-]+)\}/) do
          interpolation_text(@vars[$1])
        end
        .gsub(/\{\*([\w-]+)\}/) do
          case (point = env && env[$1])
          in ["/", pattern, *]
            pattern
          in [Array | Hash => value]
            interpolation_text(value)
          else
            interpolation_text(point)
          end
        end
    end

    def assertion_label(label, env)
      block_label = env.is_a?(Hash) ? env["Label"].to_s : ""

      label = compile(label, env) if label
      label = @vars["Label"] if label.to_s.empty?
      label = join_label(block_label, label)

      interpolate(label, env).gsub("\n", "␤")
    end

    def compare(operator, got, want, label, env)
      case [operator.delete_prefix("!"), got, want]
      in ["==", Numeric, Numeric] | ["==", String, String] | ["==", true | false, true | false]
        assert(operator, got, want, got == want, label, env)
      in ["=~", String | Array, Regexp | Array]
        strings = got.is_a?(Array) ? got : [got]
        patterns = want.is_a?(Array) ? want : [want]

        strings.each do |string|
          patterns.each do |pattern|
            pattern = compile(pattern, env) if pattern.is_a?(Array) && pattern.first == "/"
            matched = string.match?(pattern) if string.is_a?(String) && pattern.is_a?(Regexp)
            assert(operator, string, pattern, matched, label, env)
          end
        end
      in ["~~", String | Array, Array]
        want.each { |item| assert(operator, got, item, got.include?(item), label, env) }
      in ["~~", String | Array, String]
        assert(operator, got, want, got.include?(want), label, env)
      else
        raise ArgumentError, "Unsupported TestML assertion: #{@stdlib.Type(got)} #{operator} #{@stdlib.Type(want)}"
      end

      NONE
    end

    def assert(operator, got, want, result, label, env)
      @vars["Got"] = got
      @vars["Want"] = want.is_a?(Regexp) ? "/#{want.source}/" : want

      label = assertion_label(label, env)
      number = @index.succ!
      emit_explicit_plan if number == 1

      result = !result if operator.start_with?("!") && !result.nil?

      status = result ? "ok" : "not ok"
      suffix = label.empty? ? "" : " - #{label}"
      tap_line "#{status} #{number}#{suffix}"

      return if result

      case operator
      when "=~", "!=~"
        diagnostic("Expected a string and a regex, got #{@stdlib.Type(got)} #{operator} #{@stdlib.Type(want)}") if result.nil?
      when "==", "!=="
        if operator == "==" && want.is_a?(String) && want.include?("\n") && show_diff(got, want)
          return
        end
        diagnostic(label.empty? ? "  Failed test" : "  Failed test '#{label}'")
        diagnostic("         got: #{diagnostic_value(got)}")
        expected = operator == "!==" ? "anything else" : want
        diagnostic("    expected: #{diagnostic_value(expected)}")
      when "~~", "!~~"
        verb = operator == "~~" ? "doesn't" : "   does"
        if got.is_a?(Array)
          diagnostic("     this list: #{got.join(" ")}\n  #{verb} contain: #{want}")
        else
          diagnostic("     this string: '#{got}'\n #{verb} contain: '#{want}'")
        end
      end
    end

    def diagnostic(message)
      $stdout.flush
      warn message.gsub(/^/, "# ")
    end

    def diagnostic_value(value)
      case value
      when true then "1"
      when false then "0"
      else "'#{value}'"
      end
    end

    def env_enabled?(name)
      ![nil, "", "0"].include?(ENV[name])
    end

    def show_diff(got, want)
      return false if [false, 0, "", "0"].include?(@vars["Diff"]) || env_enabled?("TESTML_NO_DIFF")

      require "tempfile"
      require "open3"
      Tempfile.create("testml-want") do |expected|
        expected.write(want)
        expected.close

        diff, _, status = Open3.capture3("diff", "-u", "-L", "want", "-L", "got", expected.path, "-", stdin_data: got, binmode: true)
        return false unless status.exitstatus == 1

        diagnostic(diff.force_encoding(Encoding::UTF_8).scrub)
        true
      end
    rescue Errno::ENOENT
      false
    end

    def filters?(filters, env)
      env ||= {}
      return false if env["WHEN"].to_s =~ /\AEnv:(\w+)\z/ && !env_enabled?($1)

      filters.all? do |filter|
        case filter
        when /^\*(.+)$/
          env.key?($1)
        when /^!\*(.+)$/
          !env.key?($1)
        else
          raise filter
        end
      end
    end

    def compile(expr, env)
      case expr

      # assignments
      in ["=", name, value]
        @vars[name] = compile(value, env)
      in ["||=", name, value]
        @vars[name] = compile(value, env) if @vars[name].nil?

      # statements
      in ["*", name]
        point_value(name, env)
      in ["%<>", filters, expr]
        @blocks.each do |block|
          if block["ONLY"] && !@warned_only
            $stdout.flush
            warn "Warning: TestML 'ONLY' in use."
            @warned_only = true
          end
          compile(["<>", filters, expr], block)
        end
        NONE
      in ["<>", filters, ["=>", *] => function]
        call_function(compile(function, env), [], env) if filters?(filters, env)
      in ["<>", filters, expr]
        compile(expr, env) if filters?(filters, env)
      in ["<>", filters, expr, label]
        compile(expr, env.merge("Label" => join_label(env["Label"], label))) if filters?(filters, env)
      in [".", receiver, *calls]
        compile_calls(receiver, calls, env)
      in ["%", inputs, function]
        items = compile(inputs, env)
        callable = compile(function, env)
        items.each do |item|
          @vars["_"] = item
          arguments = callable.params.empty? ? [] : [item]
          call_function(callable, arguments, env)
        end
        NONE
      in ["&", expr]
        call_function(compile(expr, env), [], env)
      in ["[]", receiver, index]
        list = compile(receiver, env)
        raise ArgumentError, "Expected a TestML list, got #{@stdlib.Type(list)}" unless list.is_a?(Array)
        list.empty? ? NONE : list[compile(index, env)]
      in [":", receiver, key]
        hash = compile(receiver, env)
        raise ArgumentError, "Expected a TestML hash, got #{@stdlib.Type(hash)}" unless hash.is_a?(Hash)
        hash[compile(key, env)]

      # assertions
      in ["==" | "!==" | "=~" | "!=~" | "~~" | "!~~" => operator, left, right, *labels]
        got = compile(left, env)
        @vars["Got"] = got if operator.end_with?("==")
        want = compile(right, env)
        @vars["Want"] = want if operator.end_with?("==")
        compare(operator, got, want, labels.first, env)

      # types
      # A literal collection wraps its contents once. Its elements stay unevaluated.
      in [Array | Hash => value]
        value
      # The compiler also marks multiline points with "x". Their whitespace
      # is significant in the Perl and Python runners.
      in ["/", pattern, *]
        Regexp.new(pattern)
      in ["\"", value]
        interpolate(value, env)
      in ["=>", params, exprs]
        Function.new(params, exprs)
      in [String => name, *arguments]
        call(name, arguments, env)
      else
        expr
      end
    end

    def call_function(function, arguments, env, context = [])
      raise ArgumentError, "Expected a TestML function" unless function.is_a?(Function)

      params = function.params
      if params.length > 1 && context.length + arguments.length == 1
        list = context.empty? ? compile(arguments.first, env) : context.first
        if list.is_a?(Array)
          context = []
          arguments = list
        end
      end

      count = context.length + arguments.length
      if params.length != count
        raise ArgumentError, "TestML function expected #{params.length} arguments, but was called with #{count}"
      end

      # Dot calls supply a receiver that has already been evaluated.
      params.each_with_index do |param, index|
        if index < context.size
          @vars[param] = context[index]
        else
          @vars[param] = compile(arguments[index - context.size], env)
        end
      end

      function.body.each { |expr| compile(expr, env) }
      NONE
    end

    def compile_calls(callee, calls, env)
      receiver = NONE
      pending = nil

      [callee, *calls].each_with_index do |step, index|
        if index.zero?
          receiver = compile(step, env)
        elsif step == ["Catch"]
          raise ArgumentError, "Catch without a pending error" unless pending
          receiver = pending.is_a?(Error) ? pending : Error.new(pending.message)
          pending = nil
        elsif !pending
          context = receiver.equal?(NONE) ? [] : [receiver]
          case step
          in ["=>", *]
            receiver = call_function(compile(step, env), [], env, context)
          in [String => name, *arguments]
            receiver = call(name, arguments, env, context)
          end
        end
      rescue StandardError => error
        pending = error
      end

      raise pending if pending
      receiver
    end

    def call(name, arguments, env, context = [])
      value = @vars[name]
      unless value.nil?
        return value if context.empty? && arguments.empty?
        return call_function(value, arguments, env, context)
      end

      bridge_call = name.match?(/\A[a-z]/)
      target = bridge_call ? bridge : @stdlib

      method_name = bridge_call ? name.tr("-", "_") : name
      method = target.public_method(method_name) if target.respond_to?(method_name)
      if !method || Object.ancestors.include?(method.owner)
        kind = bridge_call ? "bridge" : "standard library"
        raise ArgumentError, "Unknown TestML #{kind} function: #{name}"
      end

      args = context + arguments.map { |arg| compile(arg, env) }
      args.reject! { |arg| arg.equal?(NONE) }
      return method.call(*args) { env } unless bridge_call

      result = method.call(*args)
      return NONE if result.nil?

      result.equal?(NULL) ? nil : result
    rescue LoadError, SyntaxError => error
      raise Error.new(error.message)
    end
  end
end
