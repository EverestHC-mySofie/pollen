# frozen_string_literal: true

module Pollen
  class Middleware
    UUID_REGEXP = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/
    REJECTIONS = {
      Errors::AuthenticationFailure => [401, 'authentification failed'],
      Errors::StreamNotFound => [404, 'stream not found'],
      Errors::TooManyConnections => [429, 'too many connections for its owner']
    }.freeze

    def initialize(app)
      @app = app
      @server = Pollen.server
      @route = @server.configuration.route_regexp
    end

    def call(env)
      request = Rack::Request.new(env)
      if @server.started? && (stream_id = request.path.match(@route)&.captures&.first)
        raise 'Unable to hijack HTTP connection' unless env['rack.hijack?']

        authenticate_and_hijack(request, env, stream_id)
      else
        @app.call(env)
      end
    end

    private

    def authenticate_and_hijack(request, env, stream_id)
      owner = authenticate_owner(stream_id, request, env)
      stream = load_stream(owner, stream_id, request, env)
      hijack(env, stream, reserve_connection(owner, stream_id))
      [200, {}, []]
    rescue *REJECTIONS.keys => e
      reject(stream_id, e)
    end

    def reject(stream_id, error)
      status, reason = REJECTIONS.fetch(error.class)
      Pollen.logger&.info "Rejected connection to stream #{stream_id}, #{reason}"
      [status, {}, []]
    end

    def hijack(env, stream, release)
      @server.accept(env['rack.hijack'].call, stream, release)
    rescue StandardError
      release.call
      raise
    end

    def reserve_connection(owner, stream_id)
      @server.reserve_connection(owner).tap do |release|
        raise Errors::TooManyConnections, "Too many connections, stream #{stream_id}" if release.nil?
      end
    end

    def authenticate_owner(stream_id, request, env)
      authenticator.call(request, env).tap do |owner|
        raise Errors::AuthenticationFailure, "Unable to authenticate user on stream #{stream_id}" if owner.nil?
      end
    end

    def load_stream(owner, stream_id, request, env)
      stream_loader.call(owner, stream_id, request, env).tap do |stream|
        raise Errors::StreamNotFound, "Unable to find stream with ID #{stream_id}" if stream.nil?
      end
    end

    def authenticator
      @server.configuration.authenticator
    end

    def stream_loader
      @server.configuration.stream_loader
    end
  end
end
