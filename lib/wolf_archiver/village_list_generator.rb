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
    # @param html_content [String] village_list.htmlのHTMLコンテンツ
    # @return [String] 生成されたHTML
    def generate(html_content)
      @logger.info('村一覧HTML生成開始')
      
      doc = Nokogiri::HTML(html_content)
      villages = extract_villages(doc)
      
      if villages.empty?
        @logger.warn('村一覧が見つかりませんでした')
        return generate_empty_html
      end
      
      @logger.info("#{villages.size}件の村を検出しました")
      generate_html(villages)
    end

    private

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
