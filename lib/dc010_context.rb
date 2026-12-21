require "uri"

module DC010
  # SE Suite 3.0 adapter. This metadata belongs to the engine, not to an open tab.
  # Companion columns are required by the server's file/revision renderers.
  class SessionContext
    SEARCH_PATH = %r{\A/machete/defaultframe/\d+/1100350/search\z}
    AUTH_HEADERS = %w[authorization x-csrf-token x-xsrf-token x-requested-with].freeze
    SEARCH_COLUMNS = %w[cdDocument nmFile files fgDigitalSigned fgStatus nmDocFgStatus idDocument nmTitle
      idRevision dtDocument cdCategory idCategory fgLogo nmCategory category dtValidity cdRevision cdCreatedBy
      cdRevisionCreator cdComplexFileCont fgSignatureType fgStatusRevision fgDcRevPdfConverted fgCategoryType
      nmCreatedBy nmRevisionCreator newTimestamp digitalSignature cdAssoc fgTypeRevision cdAssocRevision fgFileType favorite].freeze
    WORKFLOW_COLUMNS = %w[idObject fgDeadline attachFormatter evalResult revision fgStatus slaInfo activities
      idProcess nmProcess dhStart bnSlaFinish dhFinish dhDeadline userStart processModel workflowType favorite].freeze

    def initialize(origin:, asset_prefix: -> { nil })
      @origin, @asset_prefix = origin, asset_prefix
      @lock = Mutex.new
    end

    def observe(request)
      uri = URI(request["url"].to_s)
      origin = @origin.call
      return unless same_origin?(uri, origin)
      @lock.synchronize do
        bind(origin)
        if (screen = uri.path.match(%r{\A/machete/defaultframe/(\d+)/(1100350|201206302)/search\z}))
          @search_paths[screen[2] == "1100350" ? :documentos : :workflows] = uri.path
        end
        headers = (request["headers"] || {}).each_with_object({}) do |(key, value), found|
          found[key.downcase] = value if AUTH_HEADERS.include?(key.downcase) && value.is_a?(String)
        end
        # Login/homepage APIs provide this header without opening any document module.
        @headers.merge!(headers) if uri.path.start_with?("/machete/") && headers["authorization"]
        @observed_prefix = uri.path[%r{\A/se/v\d+/}] || @observed_prefix
      end
    rescue URI::InvalidURIError
      nil
    end

    def snapshot(cookie_header: nil, resource: :documentos)
      origin = @origin.call
      return unless origin.is_a?(String) && !origin.empty?
      @lock.synchronize do
        bind(origin)
        prefix = @observed_prefix || @asset_prefix.call
        prefix = nil unless prefix.is_a?(String) && prefix.match?(%r{\A/se/v\d+/\z})
        headers = @headers.dup
        if cookie_header.is_a?(String)
          # Suite 3.0's user-session bearer is derived from its authentication cookie.
          # The provider supplies cookies scoped to the login URL, not other module paths.
          token = cookie_header.split(/;\s*/).filter_map { |part| key, value = part.split("=", 2); value if key == "se-authentication-token" }.first
          valid = token&.match?(/\A[a-z0-9_-]{16,256}\z/i)
          headers.delete("authorization")
          headers["authorization"] = "Bearer user##{token}" if valid
          missing = !valid
        end
        workflow = resource == :workflows
        { url: "#{origin}#{@search_paths.fetch(resource)}", headers: headers,
          columns: (workflow ? WORKFLOW_COLUMNS : @columns).dup, fields: @fields.dup, session_missing: !!missing,
          resource: resource, row_key: workflow ? "idObject" : "cdDocument",
          view_prefix: prefix && "#{origin}#{prefix}generic/gn_eletronicfile_view/1.1/view_eletronic_file.php" }
      end
    end

    private

    def bind(origin)
      return if @bound_origin == origin
      @bound_origin = origin
      @headers, @fields = {}, { responsavel: "nmAuthor" }
      @columns = SEARCH_COLUMNS
      # DC010's query controller belongs to 87. The document module/shortcut uses 73,
      # but its query route can search successfully and then deny /extra-fields.
      # Use the actual query route from the first call, without depending on an open tab.
      @search_paths = { documentos: "/machete/defaultframe/87/1100350/search", workflows: "/machete/defaultframe/106/201206302/search" }
      @observed_prefix = nil
    end

    def same_origin?(uri, origin)
      return false unless origin
      base = URI(origin)
      uri.scheme == base.scheme && uri.host == base.host && uri.port == base.port && !uri.userinfo
    end
  end
end
