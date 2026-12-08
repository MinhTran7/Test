import java.util.ArrayList;

public class EmailProcessor {

    //hàm xử lý chuỗi và trả về chuỗi các trường hợp đạt yêu cầu
    public static ArrayList<String> processList(ArrayList<String> inputList) {
        ArrayList<String> resultList = new ArrayList<>();

        //kiểm tra xem cả list có null hay không
        if (inputList == null) {
            return resultList;
        }

        for (String item : inputList) {
            //Bỏ qua chuỗi null hoặc không chứa '@'
            if (item == null || !item.contains("@")) {
                continue;
            }

            //Tìm vị trí '@' cuối cùng
            int lastAtIndex = item.lastIndexOf("@");

            //Lấy phần trước '@' cuối và xóa các '@' thừa trong đó
            String namePart = item.substring(0, lastAtIndex);
            String cleanName = namePart.replace("@", "");

            //tên đã làm sạch + "@..."
            resultList.add(cleanName + "@...");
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

        ArrayList<String> result = processList(list);

        System.out.println("Danh sach ban dau: " + list);
        System.out.println("Ket qua:");
        for (String email : result) {
            System.out.println("  " + email);
        }
    }
}
