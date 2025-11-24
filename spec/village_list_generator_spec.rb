# frozen_string_literal: true

require 'spec_helper'
require 'wolf_archiver/village_list_generator'

RSpec.describe WolfArchiver::VillageListGenerator do
  let(:site_config) do
    double('SiteConfig', pages: { village_list_select_name: 'VILLAGENO' })
  end
  
  let(:path_mapper) do
    double('PathMapper')
  end
  
  let(:generator) { described_class.new(site_config, path_mapper) }

  describe '#generate' do
    context '村一覧HTMLにselectboxが含まれる場合' do
      let(:html_content) do
        <<~HTML
          <!DOCTYPE html>
          <html>
          <head>
            <title>村一覧</title>
          </head>
          <body>
            <form>
              <select name="VILLAGENO">
                <option value="1">村 1番 Test村</option>
                <option value="2">村 2番 仏蘭西村</option>
                <option value="3">村 3番 アリアハン村</option>
              </select>
            </form>
          </body>
          </html>
        HTML
      end

      it '村情報を抽出してHTMLを生成する' do
        result = generator.generate(html_content)
        
        expect(result).to include('<!DOCTYPE html>')
        expect(result).to include('<title>村一覧</title>')
        expect(result).to include('全 3 村')
        expect(result).to include('<a href="villages/1/index.html">村 1番 Test村</a>')
        expect(result).to include('<a href="villages/2/index.html">村 2番 仏蘭西村</a>')
        expect(result).to include('<a href="villages/3/index.html">村 3番 アリアハン村</a>')
      end
    end

    context '村一覧HTMLにselectboxが含まれない場合' do
      let(:html_content) do
        <<~HTML
          <!DOCTYPE html>
          <html>
          <head>
            <title>村一覧</title>
          </head>
          <body>
            <p>村がありません</p>
          </body>
          </html>
        HTML
      end

      it '空の村一覧HTMLを生成する' do
        result = generator.generate(html_content)
        
        expect(result).to include('<!DOCTYPE html>')
        expect(result).to include('村が見つかりませんでした')
      end
    end

    context 'HTMLエスケープが必要な村名の場合' do
      let(:html_content) do
        <<~HTML
          <!DOCTYPE html>
          <html>
          <body>
            <select name="VILLAGENO">
              <option value="1">村 1番 &lt;Test&gt;村</option>
            </select>
          </body>
          </html>
        HTML
      end

      it '村名を適切にエスケープする' do
        result = generator.generate(html_content)
        
        # HTMLエスケープされていることを確認
        expect(result).to include('&lt;Test&gt;')
      end
    end
  end
end
