# frozen_string_literal: true

require 'nokogiri'

module WolfArchiver
  # VillageListGenerator - 村一覧HTMLからシンプルなHTMLを生成
  #
  # village_list.htmlに含まれるフォームのselectboxから村IDと村名を抽出し、
  # 直接リンクが貼られたシンプルなHTMLを生成します。
  class VillageListGenerator
    def initialize(site_config, path_mapper)
      @site_config = site_config
      @path_mapper = path_mapper
      @logger = LoggerConfig.logger('VillageListGenerator')
    end

    # 村一覧HTMLを生成
    #
    # @param html_content [String, nil] village_list.htmlのHTMLコンテンツ
    # @param storage [WolfArchiver::Storage, nil] フォールバック用のストレージ
    # @return [String] 生成されたHTML
    def generate(html_content, storage: nil)
      @logger.info('村一覧HTML生成開始')
      
      doc = Nokogiri::HTML(html_content) if html_content
      villages = doc ? extract_villages(doc) : []
      
      # htmlからの抽出結果が0件で、かつ storage が与えられている場合はローカルディレクトリから抽出
      if villages.empty? && storage
        @logger.info('HTMLからの村情報抽出が0件だったため、ローカルディレクトリからの抽出を試みます')
        villages = extract_villages_from_storage(storage)
      end
      
      if villages.empty?
        @logger.warn('村一覧が見つかりませんでした')
        return generate_empty_html
      end
      
      @logger.info("#{villages.size}件の村を検出しました")
      generate_html(villages)
    end

    # 既存の village_list.html のリンクを直接書き換える
    #
    # @param html_content [String] 元の HTML コンテンツ
    # @param storage [WolfArchiver::Storage] 保存先のストレージ（村の存在確認用）
    # @return [String] 書き換え後の HTML
    def modify_original(html_content, storage:)
      return html_content unless html_content

      @logger.info('村一覧HTMLの直接書き換え(inplace)開始')
      doc = Nokogiri::HTML(html_content)
      modified_count = 0
      
      doc.css('a').each do |a_tag|
        parent_text = a_tag.parent.text
        # 例: "306村" のような記述から村番号を抽出
        if parent_text.match(/(\d+)\s*村/)
          village_id = Regexp.last_match(1).to_i
          if storage.exist?("villages/#{village_id}")
            village_path = build_village_path(village_id)
            if a_tag['href'] != village_path
              a_tag['href'] = village_path
              modified_count += 1
            end
          end
        end
      end

      @logger.info("#{modified_count}件のリンクを書き換えました")
      doc.to_html
    end

    private

    # ローカルディレクトリから村情報を抽出
    #
    # @param storage [WolfArchiver::Storage] ローカルアクセス用のストレージインスタンス
    # @return [Array<Hash>] 村情報の配列
    def extract_villages_from_storage(storage)
      villages = []
      return villages unless storage.exist?('villages')
      
      # villages ディレクトリ配下のディレクトリ一覧を取得
      dir_names = storage.directories('villages')
      dir_names.each do |dir_name|
        next unless dir_name.match?(/^\d+$/)
        
        village_id = dir_name.to_i
        village_path = build_village_path(village_id)
        title = "村 #{village_id}番"
        
        # index.html または day0.html などの HTML からタイトルを抽出
        html = storage.read("villages/#{village_id}/index.html") || 
               storage.read("villages/#{village_id}/day0.html")
               
        if html && html.match(/<title>(.*?)<\/title>/i)
          extracted_title = Regexp.last_match(1).strip
          # 必要に応じてサイト名などを削る処理を入れることも可能
          title = extracted_title
        end
        
        villages << {
          id: village_id,
          name: title,
          path: village_path
        }
      end
      
      villages.sort_by { |v| v[:id] }
    end

    # HTMLから村情報を抽出
    #
    # @param doc [Nokogiri::HTML::Document] パース済みHTML
    # @return [Array<Hash>] 村情報の配列 [{id: 1, name: "Test村", path: "villages/1/index.html"}]
    def extract_villages(doc)
      villages = []
      
      select_name = @site_config.pages[:village_list_select_name]
      unless select_name
        @logger.warn('village_list_select_name が設定されていません')
        return villages
      end
      
      @logger.debug("selectタグから村情報を抽出: name='#{select_name}'")
      
      # selectタグを検索（大文字小文字を区別しない）
      selects = doc.xpath("//select[@name='#{select_name}'] | //SELECT[@name='#{select_name}']")
      @logger.debug("検出されたselect要素数: #{selects.size}")
      
      selects.each do |select|
        select.xpath('.//option | .//OPTION').each do |option|
          value = option['value']
          text = option.text.strip
          
          next unless value && value.match?(/^\d+$/)
          
          village_id = value.to_i
          village_path = build_village_path(village_id)
          
          villages << {
            id: village_id,
            name: text,
            path: village_path
          }
          
          @logger.debug("村検出: ID=#{village_id}, 名前=#{text}")
        end
      end
      
      villages.sort_by { |v| v[:id] }
    end

    # 村のパスを生成
    #
    # @param village_id [Integer] 村ID
    # @return [String] 村のindexページへの相対パス
    def build_village_path(village_id)
      "villages/#{village_id}/index.html"
    end

    # 村一覧HTMLを生成
    #
    # @param villages [Array<Hash>] 村情報の配列
    # @return [String] 生成されたHTML
    def generate_html(villages)
      <<~HTML
        <!DOCTYPE html>
        <html lang="ja">
        <head>
          <meta charset="UTF-8">
          <meta name="viewport" content="width=device-width, initial-scale=1.0">
          <title>村一覧</title>
          <style>
            body {
              font-family: sans-serif;
              max-width: 800px;
              margin: 0 auto;
              padding: 20px;
              background-color: #f5f5f5;
            }
            h1 {
              color: #333;
              border-bottom: 2px solid #666;
              padding-bottom: 10px;
            }
            ul {
              list-style-type: none;
              padding: 0;
            }
            li {
              margin: 8px 0;
              padding: 10px;
              background-color: white;
              border-radius: 4px;
              box-shadow: 0 1px 3px rgba(0,0,0,0.1);
            }
            a {
              color: #0066cc;
              text-decoration: none;
            }
            a:hover {
              text-decoration: underline;
            }
            .count {
              color: #666;
              font-size: 0.9em;
              margin-top: 10px;
            }
          </style>
        </head>
        <body>
          <h1>村一覧</h1>
          <p class="count">全 #{villages.size} 村</p>
          <ul>
        #{villages.map { |v| "    <li><a href=\"#{v[:path]}\">#{escape_html(v[:name])}</a></li>" }.join("\n")}
          </ul>
        </body>
        </html>
      HTML
    end

    # 村が見つからなかった場合のHTML生成
    #
    # @return [String] 生成されたHTML
    def generate_empty_html
      <<~HTML
        <!DOCTYPE html>
        <html lang="ja">
        <head>
          <meta charset="UTF-8">
          <meta name="viewport" content="width=device-width, initial-scale=1.0">
          <title>村一覧</title>
        </head>
        <body>
          <h1>村一覧</h1>
          <p>村が見つかりませんでした。</p>
        </body>
        </html>
      HTML
    end

    # HTMLエスケープ
    #
    # @param text [String] エスケープするテキスト
    # @return [String] エスケープされたテキスト
    def escape_html(text)
      text.gsub('&', '&amp;')
          .gsub('<', '&lt;')
          .gsub('>', '&gt;')
          .gsub('"', '&quot;')
          .gsub("'", '&#39;')
    end
  end
end
