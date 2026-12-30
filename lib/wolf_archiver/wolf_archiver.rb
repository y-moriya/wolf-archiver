# WolfArchiver - メインクラス
# 詳細仕様: spec/wolf_archiver_spec.md を参照

require 'tty-progressbar'
require 'thread'
require_relative 'village_list_generator'

module WolfArchiver
  class WolfArchiver
    def initialize(site_name:, config_path:, output_dir:)
      @logger = LoggerConfig.logger('WolfArchiver')
      @site_name = site_name
      @output_dir = output_dir

      @logger.info("WolfArchiver初期化開始: site=#{site_name}, output=#{output_dir}")

      @config_loader = ConfigLoader.new(config_path)
      @site_config = @config_loader.site(site_name)

      @downloaded_paths = Set.new
      @start_time = Time.now
      @end_time = nil

      @stats = {
        pages: { total: 0, succeeded: 0, failed: 0 },
        assets: { total: 0, succeeded: 0, failed: 0, skipped: 0 }
      }
      
      @stats_mutex = Mutex.new

      setup_modules
      @logger.info('WolfArchiver初期化完了')
    end

    def run(village_ids: nil, user_ids: nil, auto_discover: false,
            users_only: false, villages_only: false, static_only: false, force: false, concurrency: 1)
      @logger.info('=' * 60)
      @logger.info('アーカイブ処理開始')
      @logger.info("  - site: #{@site_name}")
      @logger.info("  - village_ids: #{village_ids}")
      @logger.info("  - user_ids: #{user_ids}")
      @logger.info("  - auto_discover: #{auto_discover}")
      @logger.info("  - users_only: #{users_only}")
      @logger.info("  - villages_only: #{villages_only}")
      @logger.info("  - static_only: #{static_only}")
      @logger.info("  - force: #{force}")
      
      # localhostの場合のみ並列実行を許可
      effective_concurrency = @site_config.localhost? ? concurrency : 1
      if !@site_config.localhost? && concurrency > 1
        @logger.warn("非localhostのため並列実行を無効化します（並列数: #{concurrency} → 1）")
        puts "警告: 非localhostのため並列実行を無効化します（並列数: #{concurrency} → 1）"
      end
      @logger.info("  - concurrency: #{effective_concurrency}")
      @logger.info('=' * 60)

      pages = determine_pages(
        village_ids: village_ids,
        user_ids: user_ids,
        auto_discover: auto_discover,
        users_only: users_only,
        villages_only: villages_only,
        static_only: static_only
      )

      if pages.empty?
        @logger.warn('ダウンロード対象がありません')
        puts 'ダウンロード対象がありません'
        return build_result
      end

      @logger.info("ダウンロード対象: #{pages.size}ページ")
      puts "ダウンロード対象: #{pages.size}ページ"
      process_pages(pages, force: force, concurrency: effective_concurrency)

      @end_time = Time.now
      result = build_result

      @logger.info('=' * 60)
      @logger.info(result.summary)
      @logger.info('=' * 60)
      puts '=' * 60
      puts result.summary
      puts '=' * 60

      result
    end

    # 村一覧HTMLを再生成
    #
    # 既存の village_list.html からシンプルな村一覧HTMLを再生成する。
    # サーバーへの再アクセスは行わない。
    # @param inplace [Boolean] trueの場合、既存のvillage_list.htmlのリンクを直接書き換えて上書きする
    def regenerate_village_list(inplace: false)
      @logger.info("村一覧HTML再生成開始 (inplace: #{inplace})")

      html_content = @storage.read('village_list.html')
      if html_content.nil?
        @logger.warn('village_list.html が見つかりません。ローカルディレクトリのみから抽出を試みます。')
        puts '警告: village_list.html が見つかりません。ローカルディレクトリのみから抽出を試みます。'
      end

      generator = VillageListGenerator.new(@site_config, @path_mapper)
      
      if inplace
        if html_content.nil?
          @logger.error('inplace モードですが、元となる village_list.html が存在しません')
          puts 'エラー: inplace モードですが、元となる village_list.html が存在しません。'
          return false
        end
        generated_html = generator.modify_original(html_content, storage: @storage)
        output_path = 'village_list.html'
      else
        generated_html = generator.generate(html_content, storage: @storage)
        output_path = 'village_list_generated.html'
      end

      @storage.save(output_path, generated_html)

      full_path = @storage.absolute_path(output_path)
      @logger.info("村一覧HTMLを更新しました: #{full_path}")
      puts "村一覧HTMLを更新しました: #{full_path}"
      true
    rescue StandardError => e
      @logger.error("村一覧HTML再生成に失敗しました: #{e.message}")
      @logger.debug(e.backtrace.join("\n"))
      puts "エラー: #{e.message}"
      false
    end

    private

    def setup_modules
      site_output_dir = File.join(@output_dir, @site_name)
      @storage = Storage.new(site_output_dir)

      @rate_limiter = RateLimiter.new(
        @site_config.actual_wait_time,
        enabled: !@site_config.localhost?
      )

      @fetcher = Fetcher.new(
        @site_config.base_url,
        @rate_limiter,
        timeout: 30
      )

      @parser = Parser.new(@site_config.base_url)

      @path_mapper = PathMapper.new(
        @site_config.base_url,
        @site_config.path_mapping
      )

      @asset_downloader = AssetDownloader.new(
        @fetcher,
        @storage,
        @path_mapper
      )
    end

    def determine_pages(village_ids: nil, user_ids: nil, auto_discover: false,
                        users_only: false, villages_only: false, static_only: false)
      pages = []

      if static_only
        pages.concat(build_static_pages)
        return pages
      end

      if users_only
        uids = user_ids || (auto_discover ? discover_user_ids : [])
        pages.concat(build_user_pages(uids))
        return pages
      end

      if villages_only
        vids = village_ids || (auto_discover ? discover_village_ids : [])
        pages.concat(build_village_pages(vids))
        return pages
      end

      pages << build_index_page

      if auto_discover || village_ids
        vids = village_ids || discover_village_ids
        pages.concat(build_village_pages(vids))
      end

      if auto_discover || user_ids
        uids = user_ids || discover_user_ids
        pages.concat(build_user_pages(uids))
      end

      pages.concat(build_static_pages)
      pages
    end

    def build_index_page
      query = @site_config.pages[:index]
      { url: "#{@site_config.base_url}#{query}", path: 'index.html' }
    end

    def build_village_pages(village_ids)
      pages = []

      if (query = @site_config.pages[:village_list])
        pages << { url: "#{@site_config.base_url}#{query}", path: 'village_list.html' }
      end

      # 村ページ取得のHTTPメソッドとフォームデータテンプレートを取得
      village_method = @site_config.pages[:village_method]&.upcase || 'GET'
      village_form_data_template = @site_config.pages[:village_form_data_template] || {}

      village_ids.each do |village_id|
        # 村のindexページを追加
        if (query = @site_config.pages[:village_index])
          query = query.gsub('%{village_id}', village_id.to_s)
          url = "#{@site_config.base_url}#{query}"
          path = "villages/#{village_id}/index.html"
          
          page = { url: url, path: path }
          if village_method == 'POST'
            page[:method] = 'POST'
            page[:form_data] = build_form_data(village_form_data_template, village_id: village_id)
          end
          pages << page
        end

        day_range = detect_day_range(village_id)
        min_day, max_day = day_range

        (min_day..max_day).each do |day|
          query = @site_config.pages[:village]
                              .gsub('%{village_id}', village_id.to_s)
                              .gsub('%{date}', day.to_s)

          url = "#{@site_config.base_url}#{query}"
          path = "villages/#{village_id}/day#{day}.html"

          page = { url: url, path: path }
          if village_method == 'POST'
            page[:method] = 'POST'
            page[:form_data] = build_form_data(village_form_data_template, village_id: village_id, date: day)
          end
          pages << page

          # メモページを追加
          if (memo_query = @site_config.pages[:village_memo])
            memo_query = memo_query.gsub('%{village_id}', village_id.to_s)
                                   .gsub('%{date}', day.to_s)
            memo_url = "#{@site_config.base_url}#{memo_query}"
            memo_path = "villages/#{village_id}/day#{day}memo.html"
            pages << { url: memo_url, path: memo_path }
          end

          # 履歴ページを追加
          next unless (hist_query = @site_config.pages[:village_hist])

          hist_query = hist_query.gsub('%{village_id}', village_id.to_s)
                                 .gsub('%{date}', day.to_s)
          hist_url = "#{@site_config.base_url}#{hist_query}"
          hist_path = "villages/#{village_id}/day#{day}hist.html"
          pages << { url: hist_url, path: hist_path }
        end

        # vinfoページを追加
        next unless (query = @site_config.pages[:village_info])

        query = query.gsub('%{village_id}', village_id.to_s)
        url = "#{@site_config.base_url}#{query}"
        path = "villages/#{village_id}/vinfo.html"

        pages << { url: url, path: path }
      end

      pages
    end

    # フォームデータテンプレートから実際のフォームデータを生成
    def build_form_data(template, village_id: nil, date: nil)
      form_data = {}
      template.each do |key, value|
        # 値が文字列の場合、テンプレート変数を置換
        replaced_value = value.to_s
                              .gsub('%{village_id}', village_id.to_s)
                              .gsub('%{date}', date.to_s)
        form_data[key] = replaced_value
      end
      form_data
    end

    def detect_day_range(village_id)
      # 設定された初期値（デフォルト: 0）で取得を試みる
      initial_day = @site_config.respond_to?(:initial_day) ? @site_config.initial_day : 0
      initial_day ||= 0 # nilの場合も0にする

      query = @site_config.pages[:village]
                          .gsub('%{village_id}', village_id.to_s)
                          .gsub('%{date}', initial_day.to_s)

      url = "#{@site_config.base_url}#{query}"
      @logger.debug("day範囲検出: HTMLを取得中 - URL: #{url}")

      result = @fetcher.fetch(url)
      raise "村ページの取得に失敗: village_id=#{village_id}, status=#{result.status}" unless result.success?

      @logger.debug("day範囲検出: HTML取得成功 - village_id=#{village_id}")

      utf8_html = EncodingConverter.to_utf8(result.body, @site_config.encoding)
      doc = Nokogiri::HTML(utf8_html)

      # 日数選択のセレクトボックスから最小・最大日数を取得
      # 日数選択のセレクトボックスから最小・最大日数を取得
      min_day = initial_day
      max_day = initial_day

      # doc.css("select[name=\"#{day_param}\"] option").each do |option|
      #   day = option['value'].to_i
      #   min_day = day if day < min_day
      #   max_day = day if day > max_day
      #   select_options_count += 1
      # end

      # セレクトボックスが見つからない場合は、リンクから判定
      # セレクトボックスが見つからない場合は、リンクから判定
      # if max_day == -Float::INFINITY
      @logger.debug("day範囲検出: リンクから判定 - village_id=#{village_id}")

      link_count = 0
      doc.css('a').each_with_index do |link, i|
        href = link['href']
        @logger.debug("Link check [#{i}]: #{href}") if i < 10
        next unless href =~ /[?&](?:turn|DATE|date)=(\d+)/

        day = ::Regexp.last_match(1).to_i
        min_day = day if day < min_day
        max_day = day if day > max_day
        link_count += 1
      end

      @logger.debug("day範囲検出: リンクから #{link_count} 件の日数情報を検出 - village_id=#{village_id}")
      # else
      #   @logger.debug("day範囲検出: セレクトボックスから #{select_options_count} 件のオプションを検出 - village_id=#{village_id}")
      # end

      # 見つからない場合はエラー
      if min_day == Float::INFINITY || max_day == -Float::INFINITY
        raise "day範囲の検出に失敗: village_id=#{village_id} - HTMLから日数情報を取得できませんでした"
      end

      @logger.info("村 #{village_id} のday範囲を検出: #{min_day}～#{max_day}")
      @logger.debug("day範囲検出完了: village_id=#{village_id}, min_day=#{min_day}, max_day=#{max_day}, 検出元URL=#{url}")
      [min_day, max_day]
    rescue StandardError => e
      @logger.error("day範囲の検出に失敗: village_id=#{village_id}, error=#{e.message}")
      raise # エラーを再スロー
    end

    def build_user_pages(user_ids)
      pages = []

      if (query = @site_config.pages[:user_list])
        pages << { url: "#{@site_config.base_url}#{query}", path: 'users/index.html' }
      end

      user_ids.each do |user_id|
        query = @site_config.pages[:user].gsub('%{user_id}', user_id.to_s)
        url = "#{@site_config.base_url}#{query}"
        path = "users/#{user_id}.html"

        pages << { url: url, path: path }
      end

      pages
    end

    def build_static_pages
      pages = []

      @site_config.pages[:static]&.each do |query|
        url = "#{@site_config.base_url}#{query}"

        # PathMapperを使用してパスを決定
        path = @path_mapper.url_to_path(url)

        # マッピングが見つからない場合は、従来の簡易ロジックを使用
        unless path
          if (match = query.match(/cmd=(\w+)/))
            path = "static/#{match[1]}.html"
          else
            @logger.warn("静的ページのパスを決定できませんでした: #{url}")
            next
          end
        end

        pages << { url: url, path: path }
      end

      pages
    end

    def discover_village_ids
      query = @site_config.pages[:village_list]
      unless query
        @logger.warn('自動検出スキップ: village_listページが設定されていません')
        return []
      end

      url = "#{@site_config.base_url}#{query}"
      method = @site_config.pages[:village_list_method]&.upcase || 'GET'
      @logger.info("村ID自動検出開始: #{url} (#{method})")

      # HTTPリクエストを実行（GET or POST）
      result = if method == 'POST'
                 form_data = @site_config.pages[:village_list_form_data] || {}
                 @logger.debug("POSTリクエスト: form_data=#{form_data.inspect}")
                 @fetcher.fetch_post(query, form_data)
               else
                 @fetcher.fetch(query)
               end

      unless result.success?
        @logger.error("村リストの取得に失敗: #{result.status}")
        return []
      end

      utf8_html = EncodingConverter.to_utf8(result.body, @site_config.encoding)
      doc = Nokogiri::HTML(utf8_html)

      village_ids = Set.new

      # selectタグのname属性が指定されている場合、そのoptionのvalueから村IDを抽出
      select_name = @site_config.pages[:village_list_select_name]
      if select_name
        @logger.debug("selectタグから村IDを検出: name='#{select_name}'")
        
        # 大文字小文字を区別しないセレクター
        selects = doc.xpath("//select[@name='#{select_name}'] | //SELECT[@name='#{select_name}']")
        @logger.debug("検出されたselect要素数: #{selects.size}")
        
        selects.each do |select|
          select.xpath(".//option | .//OPTION").each do |option|
            value = option['value']
            next unless value

            # valueが数値の場合は村IDとして追加
            if value.match(/^\d+$/)
              village_ids.add(value.to_i)
              @logger.debug("selectから村ID検出: #{value}")
            end
          end
        end
        @logger.info("selectタグから#{village_ids.size}件の村IDを検出")
      end

      # リンクからも村IDを抽出（従来の方法）
      doc.css('a').each do |link|
        href = link['href']
        next unless href

        village_ids.add(::Regexp.last_match(1).to_i) if href.match(/[vid|NO]=(\d+)/)
      end

      sorted_ids = village_ids.to_a.sort
      @logger.info("村ID自動検出完了: #{sorted_ids.size}件検出 (#{sorted_ids.join(', ')})")
      sorted_ids
    end

    def discover_user_ids
      query = @site_config.pages[:user_list]
      unless query
        @logger.warn('自動検出スキップ: user_listページが設定されていません')
        return []
      end

      url = "#{@site_config.base_url}#{query}"
      @logger.info("ユーザーID自動検出開始: #{url}")

      result = @fetcher.fetch(url)
      unless result.success?
        @logger.error("ユーザーリストの取得に失敗: #{result.status}")
        return []
      end

      utf8_html = EncodingConverter.to_utf8(result.body, @site_config.encoding)
      doc = Nokogiri::HTML(utf8_html)

      # ユーザーページURLのパターンから、ユーザーIDを表すパラメータ名を特定
      user_page_query = @site_config.pages[:user]
      unless user_page_query
        @logger.warn('自動検出スキップ: userページが設定されていません')
        return []
      end

      # %{user_id} がどのパラメータに割り当てられているかを探す
      # 例: "?cmd=ulog&uid=%{user_id}" -> "uid"
      param_match = user_page_query.match(/[?&]([^=]+)=%\{user_id\}/)
      unless param_match
        @logger.warn("自動検出スキップ: userページの定義からユーザーIDパラメータを特定できませんでした: #{user_page_query}")
        return []
      end

      user_id_param = param_match[1]
      # パラメータ名を使って正規表現を作成 (例: /[?&]uid=([^&]+)/)
      # 数値だけでなく文字列のIDもサポートするため ([^&]+) を使用
      regex = /[?&]#{Regexp.escape(user_id_param)}=([^&]+)/

      user_ids = Set.new
      doc.css('a').each do |link|
        href = link['href']
        next unless href

        if (match = href.match(regex))
          user_ids.add(match[1])
        end
      end

      sorted_ids = user_ids.to_a.sort
      @logger.info("ユーザーID自動検出完了: #{sorted_ids.size}件検出")
      sorted_ids
    end

    def process_pages(pages, force: false, concurrency: 1)
      @logger.info("ページ処理開始: #{pages.size}件（並列数: #{concurrency}）")
      progressbar = TTY::ProgressBar.new(
        '[:bar] :current/:total :percent',
        total: pages.size
      )

      pages.each { |page| @downloaded_paths.add(page[:path]) }

      queue = Queue.new
      pages.each { |page| queue << page }

      # 並列数が1の場合は従来の順次処理
      if concurrency == 1
        until queue.empty?
          page = queue.pop
          @logger.debug("ページ処理: #{page[:url]} => #{page[:path]}")

          begin
            process_single_page(page, force: force)
            @stats[:pages][:succeeded] += 1
          rescue StandardError => e
            @logger.error("ページ処理エラー: #{page[:url]} - #{e.message}")
            puts "エラー: #{page[:url]} - #{e.message}"
            @stats[:pages][:failed] += 1
          ensure
            @stats[:pages][:total] += 1
            progressbar.advance
          end
        end
      else
        # 並列処理
        threads = []
        concurrency.times do
          threads << Thread.new do
            until queue.empty?
              begin
                page = queue.pop(true) # non_block = true
              rescue ThreadError
                # キューが空の場合
                break
              end

              @logger.debug("ページ処理: #{page[:url]} => #{page[:path]}")

              begin
                process_single_page(page, force: force)
                @stats_mutex.synchronize do
                  @stats[:pages][:succeeded] += 1
                end
              rescue StandardError => e
                @logger.error("ページ処理エラー: #{page[:url]} - #{e.message}")
                puts "エラー: #{page[:url]} - #{e.message}"
                @stats_mutex.synchronize do
                  @stats[:pages][:failed] += 1
                end
              ensure
                @stats_mutex.synchronize do
                  @stats[:pages][:total] += 1
                end
                progressbar.advance
              end
            end
          end
        end

        threads.each(&:join)
      end

      progressbar.finish
      @logger.info("ページ処理完了: 成功=#{@stats[:pages][:succeeded]}, 失敗=#{@stats[:pages][:failed]}")
    end

    def process_single_page(page, force: false)
      if !force && @storage.exist?(page[:path])
        @logger.debug("ページスキップ(既存): #{page[:path]}")
        return
      end

      @logger.debug("ページ上書き: #{page[:path]}") if force && @storage.exist?(page[:path])

      # HTTPリクエスト実行（GET or POST）
      result = if page[:method] == 'POST' && page[:form_data]
                 @logger.debug("POSTリクエスト: #{page[:url]}, form_data=#{page[:form_data].inspect}")
                 # URLからbase_url以降の部分を抽出してfetcherに渡す
                 # page[:url]は完全なURLなので、base_urlを除去する
                 relative_path = page[:url].sub(@site_config.base_url, '')
                 @fetcher.fetch_post(relative_path, page[:form_data])
               else
                 @fetcher.fetch(page[:url])
               end

      raise "HTTP失敗: #{result.status}" unless result.success?

      utf8_html = EncodingConverter.to_utf8(result.body, @site_config.encoding)
      parse_result = @parser.parse(utf8_html, page[:url])

      if @site_config.assets[:download] && parse_result.assets.any?
        download_result = @asset_downloader.download(parse_result.assets)

        @stats_mutex.synchronize do
          @stats[:assets][:total] += download_result.total
          @stats[:assets][:succeeded] += download_result.succeeded.size
          @stats[:assets][:failed] += download_result.failed.size
          @stats[:assets][:skipped] += download_result.skipped.size
        end
      end

      base_domain = URI.parse(@site_config.base_url).host
      rewriter = LinkRewriter.new(base_domain, @path_mapper, @downloaded_paths)
      rewritten_html = rewriter.rewrite(parse_result, page[:path])

      @storage.save(page[:path], rewritten_html)
      
      # village_list.htmlを保存した場合、設定フラグに応じて簡易版HTMLを生成
      generate_village_list_html(rewritten_html) if page[:path] == 'village_list.html'
    end

    # 村一覧の簡易版HTMLを生成
    #
    # @param html_content [String] village_list.htmlのHTMLコンテンツ
    def generate_village_list_html(html_content)
      @logger.info('村一覧の簡易版HTML生成を開始します')

      # 設定フラグをチェック
      return unless @site_config.generate_village_list_html
      
      begin
        generator = VillageListGenerator.new(@site_config, @path_mapper)
        generated_html = generator.generate(html_content)
        
        output_path = 'village_list_generated.html'
        @storage.save(output_path, generated_html)
        
        @logger.info("村一覧の簡易版HTMLを生成しました: #{output_path}")
      rescue StandardError => e
        @logger.error("村一覧の簡易版HTML生成に失敗しました: #{e.message}")
        @logger.debug(e.backtrace.join("\n"))
      end
    end

    def build_result
      ArchiveResult.new(
        total_pages: @stats[:pages][:total],
        succeeded_pages: @stats[:pages][:succeeded],
        failed_pages: @stats[:pages][:failed],
        total_assets: @stats[:assets][:total],
        succeeded_assets: @stats[:assets][:succeeded],
        failed_assets: @stats[:assets][:failed],
        skipped_assets: @stats[:assets][:skipped],
        start_time: @start_time,
        end_time: @end_time || Time.now
      )
    end
  end

  class ArchiveResult
    attr_reader :total_pages, :succeeded_pages, :failed_pages, :total_assets, :succeeded_assets, :failed_assets,
                :skipped_assets, :start_time, :end_time

    def initialize(total_pages:, succeeded_pages:, failed_pages:,
                   total_assets:, succeeded_assets:, failed_assets:, skipped_assets:,
                   start_time:, end_time:)
      @total_pages = total_pages
      @succeeded_pages = succeeded_pages
      @failed_pages = failed_pages
      @total_assets = total_assets
      @succeeded_assets = succeeded_assets
      @failed_assets = failed_assets
      @skipped_assets = skipped_assets
      @start_time = start_time
      @end_time = end_time
    end

    def duration
      @end_time - @start_time
    end

    def summary
      <<~SUMMARY
        アーカイブ完了

        ページ:
          合計: #{@total_pages}件
          成功: #{@succeeded_pages}件
          失敗: #{@failed_pages}件

        アセット:
          合計: #{@total_assets}件
          成功: #{@succeeded_assets}件
          失敗: #{@failed_assets}件
          スキップ: #{@skipped_assets}件
      SUMMARY
    end
  end
end
