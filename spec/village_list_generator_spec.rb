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
    context 'HTMLからの抽出が0件で、storageが指定されている場合' do
      let(:html_content) { '<!DOCTYPE html><html><body><p>No villages</p></body></html>' }
      let(:storage) { instance_double('WolfArchiver::Storage') }

      before do
        allow(storage).to receive(:exist?).with('villages').and_return(true)
        allow(storage).to receive(:directories).with('villages').and_return(['2', '1', 'invalid'])
        allow(storage).to receive(:read).with('villages/1/index.html').and_return('<title>村 1番 はじまりの村</title>')
        allow(storage).to receive(:read).with('villages/2/index.html').and_return(nil)
        allow(storage).to receive(:read).with('villages/2/day0.html').and_return('<title>村 2番 ふたつの村</title>')
      end

      it 'ローカルディレクトリから情報を抽出して生成する' do
        result = generator.generate(html_content, storage: storage)
        
        expect(result).to include('<!DOCTYPE html>')
        expect(result).to include('全 2 村')
        expect(result).to include('<a href="villages/1/index.html">村 1番 はじまりの村</a>')
        expect(result).to include('<a href="villages/2/index.html">村 2番 ふたつの村</a>')
        
        # 順番がID順にソートされていること
        expect(result.index('村 1番')).to be < result.index('村 2番')
      end
    end

    context 'HTMLからの抽出が0件で、storageのvillagesディレクトリが存在しない場合' do
      let(:html_content) { nil }
      let(:storage) { instance_double('WolfArchiver::Storage') }

      before do
        allow(storage).to receive(:exist?).with('villages').and_return(false)
      end

      it '空の村一覧HTMLを生成する' do
        result = generator.generate(html_content, storage: storage)
        
        expect(result).to include('<!DOCTYPE html>')
        expect(result).to include('村が見つかりませんでした')
      end
    end
  end

  describe '#modify_original' do
    let(:storage) { instance_double('WolfArchiver::Storage') }
    let(:html_content) do
      <<~HTML
        <!DOCTYPE html>
        <html>
        <body>
          <h2>村リスト</h2>
          <table>
            <tr>
              <td>306村 <a href=".">最果ての村</a></td>
              <td>125村 <a href=".">Mr.ドーナツ川村</a></td>
            </tr>
          </table>
        </body>
        </html>
      HTML
    end

    before do
      allow(storage).to receive(:exist?).with('villages/306').and_return(true)
      allow(storage).to receive(:exist?).with('villages/125').and_return(false)
    end

    it '保存されている村のリンクのみを置き換える' do
      result = generator.modify_original(html_content, storage: storage)
      
      # 存在する306村はリンクが適切なパスに書き換わる
      expect(result).to include('306村 <a href="villages/306/index.html">最果ての村</a>')
      
      # 存在しない125村は元のまま
      expect(result).to include('125村 <a href=".">Mr.ドーナツ川村</a>')
    end

    it 'html_contentがnilの場合はnilを返す' do
      expect(generator.modify_original(nil, storage: storage)).to be_nil
    end
  end
end
