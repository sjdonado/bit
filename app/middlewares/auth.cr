module App::Middlewares
  class Auth < Kemal::Handler
    include App::Models
    include App::Lib

    exclude ["/api/ping", "/:slug"]

    def call(env)
      return call_next(env) if exclude_match?(env)
      begin
        # A blank key must never match, even if a user was stored with one.
        api_key = env.request.headers["X-Api-Key"].presence || raise KeyError.new("X-Api-Key")
        user = Database.get_by!(User, api_key: api_key)
        env.set "user", user
      rescue exception
        raise App::UnauthorizedException.new(env)
      end
      call_next(env)
    end
  end
end
