import java.util.ArrayList;

public class EmailProcessor {

    // Ký tự dùng để nhận biết email
    private static final String AT_SIGN = "@";

    // Chuỗi thêm vào ngay sau dấu '@' cuối cùng
    private static final String ELLIPSIS = "...";

    // Vị trí bắt đầu cắt chuỗi (đầu chuỗi)
    private static final int START_INDEX = 0;

    // Chuỗi rỗng, dùng để xóa AT_SIGN thừa
    private static final String EMPTY = "";

    /**
     * Lọc các chuỗi có chứa AT_SIGN trong danh sách. Mỗi chuỗi được cắt tại
     * dấu AT_SIGN cuối cùng, rồi thêm ELLIPSIS ngay sau dấu đó.
     *
     * Cách xử lý từng phần tử:
     *  - Bỏ qua phần tử null hoặc không chứa AT_SIGN.
     *  - Lấy phần đứng trước dấu AT_SIGN cuối cùng làm phần tên.
     *  - Xóa mọi AT_SIGN còn sót lại trong phần tên.
     *  - Giữ lại dấu AT_SIGN cuối, bỏ phần sau nó (tên miền) và thêm ELLIPSIS.
     *
     * Ví dụ:
     *  "dungtt@gmail.com"            -> "dungtt@..."
     *  "d@ung@vsi-international.com" -> "dung@..."
     *  "@@@gmail.com"                -> "@..."
     *  "Java"                        -> (bị bỏ qua)
     *
     * @param listEmail danh sách chuỗi đầu vào (có thể null)
     * @return danh sách mới chứa kết quả, rỗng nếu listEmail là null
     */
    public static ArrayList<String> formatEmail(ArrayList<String> listEmail) {
        ArrayList<String> resultList = new ArrayList<>();

        //kiểm tra xem cả list có null hay không
        if (listEmail == null) {
            return resultList;
        }

        for (String item : listEmail) {
            //Bỏ qua chuỗi null hoặc không chứa AT_SIGN
            if (item == null || !item.contains(AT_SIGN)) {
                continue;
            }

            //Tìm vị trí AT_SIGN cuối cùng
            int lastAtIndex = item.lastIndexOf(AT_SIGN);

            //Lấy phần trước AT_SIGN cuối và xóa các AT_SIGN thừa trong đó
            String namePart = item.substring(START_INDEX, lastAtIndex);
            String cleanName = namePart.replace(AT_SIGN, EMPTY);

            //Giữ dấu AT_SIGN cuối, rồi thêm ELLIPSIS ngay sau nó
            resultList.add(cleanName + AT_SIGN + ELLIPSIS);
        }

        return resultList;
    }

    public static void main(String[] args) {
        ArrayList<String> list = new ArrayList<>();
        list.add("Java");
        list.add("JavaCore");
        list.add("List");
        list.add("ArrayList");
        list.add("tran.the.dung@vsi-international.com");
        list.add("dungtt@gmail.com");
        list.add("d@ung@vsi-international.com");
        list.add("VietSoftw@re@vsi-international.com");
        list.add("@@@gmail.com");

        ArrayList<String> result = formatEmail(list);

        System.out.println("Danh sach ban dau: " + list);
        System.out.println("Ket qua:");
        for (String email : result) {
            System.out.println("  " + email);
        }
    }
}
