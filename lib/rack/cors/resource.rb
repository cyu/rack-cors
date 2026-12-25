# frozen_string_literal: true

module Rack
  class Cors
    class Resource
      # All CORS routes need to accept CORS simple headers at all times
      # {https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Access-Control-Allow-Headers}
      CORS_SIMPLE_HEADERS = %w[accept accept-language content-language content-type].freeze
      CORS_SIMPLE_HEADERS_MAP = {
        'accept' => true,
        'accept-language' => true,
        'content-language' => true,
        'content-type' => true
      }.freeze
      USE_HEADER_HASH = !defined?(Rack::Headers)
      COMMA_SPLIT_REGEX = /,\s*/.freeze
      private_constant :CORS_SIMPLE_HEADERS_MAP, :USE_HEADER_HASH, :COMMA_SPLIT_REGEX

      attr_accessor :path, :headers, :credentials, :pattern, :if_proc
      attr_reader :methods, :expose, :max_age, :vary_headers

      def initialize(public_resource, path, opts = {})
        raise CorsMisconfigurationError if public_resource && opts[:credentials] == true

        self.path         = path
        self.credentials  = public_resource ? false : (opts[:credentials] == true)
        self.max_age      = opts[:max_age] || 7200
        self.pattern      = compile(path)
        self.if_proc      = opts[:if]
        self.vary_headers = opts[:vary] && [opts[:vary]].flatten
        @public_resource  = public_resource

        self.headers = case opts[:headers]
                       when :any then :any
                       when nil then nil
                       else
                         [opts[:headers]].flatten.collect(&:downcase)
                       end

        self.methods = case opts[:methods]
                       when :any then %i[get head post put patch delete options]
                       else
                         ensure_enum(opts[:methods]) || [:get]
                       end.map(&:to_s)

        self.expose = opts[:expose] ? [opts[:expose]].flatten : nil
      end

      def methods=(value)
        @methods = value
        @allow_methods_header = nil
        @allowed_methods_lookup = nil
      end

      def expose=(value)
        @expose = value
        @expose_headers = nil
      end

      def max_age=(value)
        @max_age = value
        @max_age_header = nil
      end

      def vary_headers=(value)
        @vary_headers = value
        @effective_vary_headers = nil
        @default_vary_header = nil
      end

      def effective_vary_headers
        @effective_vary_headers ||=
          if @vary_headers&.any?
            @vary_headers
          else
            Rack::Cors::DEFAULT_VARY_HEADERS
          end
      end

      def default_vary_header
        @default_vary_header ||=
          if effective_vary_headers.equal?(Rack::Cors::DEFAULT_VARY_HEADERS)
            Rack::Cors::DEFAULT_VARY_HEADER
          else
            effective_vary_headers.uniq.join(', ').freeze
          end
      end

      def matches_path?(path)
        if pattern.is_a?(Regexp)
          pattern.match?(path)
        else
          pattern =~ path
        end
      end

      def match?(path, env)
        matches_path?(path) && (if_proc.nil? || if_proc.call(env))
      end

      def process_preflight(env, result)
        request_method = env[Rack::Cors::HTTP_ACCESS_CONTROL_REQUEST_METHOD]
        if request_method.nil?
          result.miss(Result::MISS_NO_METHOD)
          return {}
        end
        unless allow_method?(request_method)
          result.miss(Result::MISS_DENY_METHOD)
          return {}
        end

        request_headers = env[Rack::Cors::HTTP_ACCESS_CONTROL_REQUEST_HEADERS]
        if request_headers && !allow_headers?(request_headers)
          result.miss(Result::MISS_DENY_HEADER)
          return {}
        end

        result.hit = true
        to_preflight_headers(env)
      end

      def to_headers(env)
        h = {
          'access-control-allow-origin' => origin_for_response_header(env[Rack::Cors::HTTP_ORIGIN]),
          'access-control-allow-methods' => allow_methods_header,
          'access-control-expose-headers' => expose_headers,
          'access-control-max-age' => max_age_header
        }
        h['access-control-allow-credentials'] = 'true' if credentials
        USE_HEADER_HASH ? Rack::Utils::HeaderHash.new(h) : h
      end

      protected

      def public_resource?
        @public_resource
      end

      def origin_for_response_header(origin)
        return '*' if public_resource?

        origin
      end

      def to_preflight_headers(env)
        h = to_headers(env)
        request_headers = env[Rack::Cors::HTTP_ACCESS_CONTROL_REQUEST_HEADERS]
        h['access-control-allow-headers'] = request_headers if request_headers
        h
      end

      def allow_method?(request_method)
        lookup = allowed_methods_lookup
        lookup.key?(request_method) || lookup.key?(request_method.downcase)
      end

      def allow_headers?(request_headers)
        return true if @headers == :any

        allowed = @headers
        if request_headers.is_a?(String)
          return allow_header?(request_headers, allowed) unless request_headers.include?(',')

          request_headers = request_headers.split(COMMA_SPLIT_REGEX)
        end

        request_headers.all? { |header| allow_header?(header, allowed) }
      end

      def allow_header?(header, allowed)
        downcased = header.downcase
        CORS_SIMPLE_HEADERS_MAP.key?(downcased) || allowed&.include?(downcased)
      end

      def allow_methods_header
        @allow_methods_header ||= methods.collect { |m| m.to_s.upcase }.join(', ').freeze
      end

      def allowed_methods_lookup
        return @allowed_methods_lookup if @allowed_methods_lookup

        map = {}
        methods.each do |m|
          str = m.to_s
          map[str] = true
          map[str.upcase] = true
        end
        @allowed_methods_lookup = map
      end

      def expose_headers
        @expose_headers ||= expose.nil? ? '' : expose.join(', ').freeze
      end

      def max_age_header
        @max_age_header ||= max_age.to_s.freeze
      end

      def ensure_enum(var)
        return nil if var.nil?

        [var].flatten
      end

      def compile(path)
        if path.respond_to? :to_str
          special_chars = %w[. + ( ) $]
          pattern =
            path.to_str.gsub(%r{((:\w+)|/\*|[\*#{special_chars.join}])}) do |match|
              case match
              when '/*'
                '\\/?(.*?)'
              when '*'
                '(.*?)'
              when *special_chars
                Regexp.escape(match)
              else
                '([^/?&#]+)'
              end
            end
          /^#{pattern}$/
        elsif path.respond_to? :match
          path
        else
          raise TypeError, path
        end
      end

      def header_proc
        @header_proc ||= begin
          if defined?(Rack::Headers)
            ->(h) { h }
          else
            ->(h) { Rack::Utils::HeaderHash.new(h) }
          end
        end
      end
    end
  end
end
