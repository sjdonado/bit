module App::Controllers
  class LinkController < App::Lib::BaseController
    include App::Models
    include App::Lib
    include App::Services

    def initialize(@env : HTTP::Server::Context)
      super(@env)
    end

    def create
      body = parse_body(["url"])
      url = body["url"].to_s

      query = Database::Query.where(url: url, user_id: current_user_id).limit(1)
      existing_link = Database.all(Link, query).first?
      if existing_link
        existing_link.clicks = recent_clicks(existing_link.id.as(Int64))
        return render_json({"data" => App::Serializers::Link.new(existing_link)})
      end

      link = Link.new
      link.url = url
      link.user_id = current_user_id
      link.slug = SlugService.shorten_url(url, current_user_id)

      changeset = Database.insert(link)
      if !changeset.valid?
        raise App::UnprocessableEntityException.new(@env, map_changeset_errors(changeset.errors))
      end

      inserted_link = Database.get!(Link, changeset.instance.id)

      render_json({"data" => App::Serializers::Link.new(inserted_link)}, 201)
    end

    def list_all
      limit, cursor = pagination_params

      query = Database::Query.where(user_id: current_user_id)
      query = query.where("id < ?", cursor) if cursor
      query = query.order_by("id DESC").limit(limit + 1)

      links = Database.all(Link, query)

      paginated_response(links, limit) { |link| App::Serializers::Link.new(link) }
    end

    def get
      link_id = link_id_param

      query = Database::Query.where(id: link_id, user_id: current_user_id).limit(1)
      link = Database.all(Link, query).first?
      raise App::NotFoundException.new(@env) if link.nil?

      link.clicks = recent_clicks(link_id)

      render_json({"data" => App::Serializers::Link.new(link)})
    end

    def list_clicks
      link_id = link_id_param

      # Verify link exists and belongs to user
      link_query = Database::Query.where(id: link_id, user_id: current_user_id).limit(1)
      link = Database.all(Link, link_query).first?
      raise App::NotFoundException.new(@env) if link.nil?

      limit, cursor = pagination_params

      query = Database::Query.where(link_id: link_id)
      query = query.where("id < ?", cursor) if cursor
      query = query.order_by("id DESC").limit(limit + 1)

      clicks = Database.all(Click, query)

      paginated_response(clicks, limit) { |click| App::Serializers::Click.new(click) }
    end

    def update
      id = link_id_param
      body = parse_body(["url"])
      new_url = body["url"].to_s

      query = Database::Query.where(id: id).limit(1)
      link = Database.all(Link, query).first?

      raise App::NotFoundException.new(@env) if link.nil?
      raise App::ForbiddenException.new(@env) if link.user_id != current_user_id

      if new_url == link.url
        link.clicks = recent_clicks(id)
        return render_json({"data" => App::Serializers::Link.new(link)})
      end

      # Check for existing URL
      existing_query = Database::Query.where(url: new_url, user_id: current_user_id).limit(1)
      if Database.all(Link, existing_query).first?
        raise App::UnprocessableEntityException.new(@env, { "url" => ["URL already exists"] })
      end

      link.url = new_url
      link.slug = SlugService.shorten_url(new_url, current_user_id)

      changeset = Database.update(link)
      if !changeset.valid?
        raise App::UnprocessableEntityException.new(@env, map_changeset_errors(changeset.errors))
      end

      link.clicks = recent_clicks(id)
      render_json({"data" => App::Serializers::Link.new(link)})
    end

    def delete
      id = link_id_param

      link = Database.get(Link, id)
      raise App::NotFoundException.new(@env) if !link
      raise App::ForbiddenException.new(@env) if link.user_id != current_user_id

      rows_affected = 0_i64
      Database.config.get_connection.transaction do |transaction|
        transaction.connection.exec("DELETE FROM clicks WHERE link_id = (?)", link.id)
        rows_affected = transaction.connection.exec("DELETE FROM links WHERE id = (?)", link.id).rows_affected
      end
      if rows_affected == 0
        raise App::UnprocessableEntityException.new(@env, { "id" => ["Row delete failed"] })
      end

      @env.response.status_code = 204
    end

    # Anyone can add clicks, so a link response never loads all of them.
    private def recent_clicks(link_id : Int64)
      Database.all(Click, Database::Query.where(link_id: link_id).order_by("id DESC").limit(100))
    end

    private def current_user : User
      @env.get("user").as(User)
    end

    private def current_user_id : Int64
      current_user.id.as(Int64)
    end

    private def pagination_params
      limit = (@env.params.query["limit"]? || "100").to_i32? || raise App::BadRequestException.new(@env, "limit must be an integer between 1 and 1000")
      unless (1..1000).includes?(limit)
        raise App::BadRequestException.new(@env, "limit must be between 1 and 1000")
      end

      cursor = @env.params.query["cursor"]?.try(&.to_i64?)
      if @env.params.query.has_key?("cursor") && (cursor.nil? || cursor < 1)
        raise App::BadRequestException.new(@env, "cursor must be a positive integer")
      end

      {limit, cursor}
    end

    private def link_id_param : Int64
      @env.params.url["id"].to_i64? || raise App::BadRequestException.new(@env, "id must be an integer")
    end

    private def paginated_response(items, limit)
      has_more = items.size > limit
      items = items[0...limit] if has_more
      next_cursor = has_more ? items.last.id : nil

      render_json({
        "data" => items.map { |item| yield item },
        "pagination" => {
          "has_more" => has_more,
          "next" => next_cursor
        }
      })
    end
  end
end
