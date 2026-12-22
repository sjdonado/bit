module App::Controllers
  struct ClickController
    include App::Models
    include App::Lib
    include App::Services

    # Visitors control these values; the limit bounds storage and user-agent regex time.
    MAX_FIELD_SIZE = 1024

    def self.redirect_handler
      ->(env : HTTP::Server::Context) {
        link_id, url = Database.raw_query("SELECT id, url FROM links WHERE slug = (?) LIMIT 1", env.params.url["slug"]) do |result|
          result.move_next ? {result.read(Int64), result.read(String)} : nil
        end || raise App::NotFoundException.new(env)

        remote_address = env.request.headers["Cf-Connecting-Ip"]? || env.request.remote_address.to_s

        # Send redirect immediately
        env.response.status_code = 301
        env.response.headers.add("Location", url)
        env.response.headers.add("Cache-Control", "private, no-store")
        env.response.headers.add("X-Forwarded-For", remote_address)
        if user_agent = env.request.headers["User-Agent"]?
          env.response.headers.add("User-Agent", user_agent)
        end

        # non-blocking click proccessing
        spawn do
          begin
            client_ip = IpLookup.ip_from_address(remote_address)
            stored_agent = env.request.headers["User-Agent"]?.try(&.[0, MAX_FIELD_SIZE])
            family, _, _, os = UserAgent.parse(stored_agent || "")

            click = App::Models::Click.new
            click.link_id = link_id
            click.country = client_ip ? IpLookup.country(client_ip) : nil
            click.user_agent = stored_agent
            click.browser = family
            click.os = os.try &.[0]
            referer = env.request.headers["Referer"]?.try { |r| URI.parse(r).host rescue r } || env.params.query["utm_source"]? || "Direct"
            click.referer = referer[0, MAX_FIELD_SIZE]

            Database.insert(click)
          rescue ex
            Log.error { "Click tracking error: #{ex.message}" }
          end
        end
      }
    end
  end
end
